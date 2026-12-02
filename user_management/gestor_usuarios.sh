#!/usr/bin/env bash
# `set -Eeuo pipefail` detiene el script ante errores, variables no definidas o fallos en tuberías.
set -Eeuo pipefail
# Limita la separación automática de palabras a saltos de línea y tabulaciones.
IFS=$'\n\t'

# Imprime un mensaje de error común para las funciones del menú.
fail() { printf 'Error: %s\n' "$*" >&2; }

# Comprueba que la sesión tenga privilegios de administrador.
require_root() {
    if (( EUID != 0 )); then
        fail 'Ejecute este menú como root o con sudo.'
        return 1
    fi
}

# Valida el formato permitido para un nombre de usuario local.
valid_user() { [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; }

# Valida el formato permitido para un nombre de grupo local.
valid_group() { [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; }

# Pausa el menú para que el usuario pueda leer el resultado de una acción.
pause() { read -r -p 'Presione Enter para continuar...' _ || true; }

# Muestra las cuentas humanas, sus grupos y las sesiones conectadas.
list_users() {
    local uid_min=1000 username passwd uid gid gecos home shell primary groups
    if [[ -r /etc/login.defs ]]; then
        uid_min="$(awk '$1 == "UID_MIN" {print $2; exit}' /etc/login.defs)"
        [[ "$uid_min" =~ ^[0-9]+$ ]] || uid_min=1000
    fi
    printf 'Cuentas con UID >= %s y grupos asignados:\n' "$uid_min"
    printf '%-20s %-8s %-20s %-24s %s\n' 'USUARIO' 'UID' 'GRUPO PRIMARIO' 'GRUPOS' 'HOME'
    while IFS=: read -r username passwd uid gid gecos home shell; do
        [[ "$uid" =~ ^[0-9]+$ ]] || continue
        (( uid >= uid_min )) || continue
        primary="$(getent group "$gid" | cut -d: -f1 | head -n1)"
        groups="$(id -nG "$username" 2>/dev/null || printf 'no disponibles')"
        printf '%-20s %-8s %-20s %-24s %s\n' "$username" "$uid" "${primary:-desconocido}" "$groups" "$home"
    done < <(getent passwd)
    echo
    echo 'Sesiones conectadas ahora:'
    who || true
}

# Lista los grupos conocidos por el sistema.
list_groups() {
    echo 'Grupos del sistema:'
    getent group | cut -d: -f1,3 | column -t -s: 2>/dev/null || getent group | cut -d: -f1,3
}

# Crea un grupo luego de validar el nombre y comprobar que no exista.
create_group() {
    local group
    read -r -p 'Nombre del nuevo grupo: ' group || return
    valid_group "$group" || { fail 'Nombre de grupo inválido.'; return; }
    getent group "$group" >/dev/null && { fail 'Ese grupo ya existe.'; return; }
    groupadd -- "$group" && echo "Grupo creado: $group" || fail 'groupadd no pudo crear el grupo.'
}

# Borra un grupo si no es protegido ni es grupo primario de una cuenta.
delete_group() {
    local group primary answer
    read -r -p 'Grupo que desea borrar: ' group || return
    valid_group "$group" || { fail 'Nombre de grupo inválido.'; return; }
    [[ "$group" != root && "$group" != wheel ]] || { fail 'No se permite borrar root o wheel.'; return; }
    getent group "$group" >/dev/null || { fail 'El grupo no existe.'; return; }
    primary="$(getent passwd | awk -F: -v g="$(getent group "$group" | cut -d: -f3)" '$4 == g {print $1; exit}')"
    [[ -z "$primary" ]] || { fail "Es el grupo primario del usuario $primary; no se borró."; return; }
    echo 'La eliminación del grupo también retirará sus asignaciones de usuarios.'
    read -r -p "Confirmar borrado de $group (s/n): " answer || return
    [[ "$answer" =~ ^[sS]$ ]] || { echo 'Operación cancelada.'; return; }
    groupdel -- "$group" && echo "Grupo eliminado: $group" || fail 'groupdel no pudo eliminar el grupo.'
}

# Crea una cuenta con directorio personal y un grupo primario existente.
create_user() {
    local user group answer
    read -r -p 'Nombre del nuevo usuario: ' user || return
    valid_user "$user" || { fail 'Nombre de usuario inválido.'; return; }
    getent passwd "$user" >/dev/null && { fail 'Ese usuario ya existe.'; return; }
    list_groups
    read -r -p 'Grupo primario existente para el usuario: ' group || return
    valid_group "$group" && getent group "$group" >/dev/null || { fail 'Debe elegir un grupo existente válido.'; return; }
    useradd -m -g "$group" -- "$user" || { fail 'No se pudo crear la cuenta.'; return; }
    echo "Usuario creado: $user (grupo primario: $group)."
    read -r -p '¿Definir contraseña ahora? (s/n): ' answer || return
    if [[ "$answer" =~ ^[sS]$ ]]; then
        passwd "$user" || echo 'La cuenta fue creada; no se pudo definir la contraseña.'
    else
        echo 'La cuenta puede requerir una contraseña o clave SSH antes de iniciar sesión.'
    fi
}

# Elimina una cuenta después de confirmar; permite conservar o borrar su HOME.
delete_user() {
    local user answer remove_home
    read -r -p 'Usuario que desea borrar: ' user || return
    valid_user "$user" || { fail 'Nombre de usuario inválido.'; return; }
    getent passwd "$user" >/dev/null || { fail 'El usuario no existe.'; return; }
    [[ "$user" != root ]] || { fail 'No se permite borrar root.'; return; }
    echo 'Por seguridad, el directorio personal se conserva por defecto.'
    read -r -p "Confirmar borrado de la cuenta $user (s/n): " answer || return
    [[ "$answer" =~ ^[sS]$ ]] || { echo 'Operación cancelada.'; return; }
    read -r -p '¿Eliminar también su directorio personal? Esta acción borra sus archivos (s/n): ' remove_home || return
    if [[ "$remove_home" =~ ^[sS]$ ]]; then
        userdel -r -- "$user" || { fail 'No se pudo borrar la cuenta y su directorio.'; return; }
    else
        userdel -- "$user" || { fail 'No se pudo borrar la cuenta.'; return; }
    fi
    echo "Cuenta eliminada: $user"
}

# Agrega o retira una cuenta de un grupo secundario existente.
# Advierte sobre grupos privilegiados y protege el grupo primario al retirarlo.
manage_membership() {
    local user group action answer primary
    read -r -p 'Usuario existente: ' user || return
    valid_user "$user" && getent passwd "$user" >/dev/null || { fail 'El usuario no existe o el nombre no es válido.'; return; }
    list_groups
    read -r -p 'Nombre de cualquier grupo existente: ' group || return
    valid_group "$group" && getent group "$group" >/dev/null || { fail 'El grupo no existe o el nombre no es válido.'; return; }
    read -r -p 'Acción: [a]gregar usuario al grupo o [q]uitarlo: ' action || return
    case "$action" in
        a|A)
            id -nG "$user" | tr ' ' '\n' | grep -Fxq "$group" && { echo "El usuario ya pertenece a $group."; return; }
            if [[ "$group" =~ ^(wheel|sudo|docker|root)$ ]]; then
                echo "Advertencia: pertenecer a $group puede conceder privilegios elevados."
            fi
            read -r -p "Confirmar agregar $user al grupo $group (s/n): " answer || return
            [[ "$answer" =~ ^[sS]$ ]] || { echo 'Operación cancelada.'; return; }
            usermod -aG "$group" "$user" && echo "Usuario $user agregado al grupo $group." || fail 'No se pudo agregar el usuario.'
            ;;
        q|Q)
            primary="$(id -gn "$user")"
            [[ "$group" != "$primary" ]] || { fail 'No se puede retirar el grupo primario desde esta opción.'; return; }
            read -r -p "Confirmar quitar $user del grupo $group (s/n): " answer || return
            [[ "$answer" =~ ^[sS]$ ]] || { echo 'Operación cancelada.'; return; }
            gpasswd -d "$user" "$group" && echo "Usuario $user retirado del grupo $group." || fail 'No se pudo retirar el usuario.'
            ;;
        *) fail 'Acción no válida.' ;;
    esac
}

# Valida permisos ACL de tres posiciones con r, w, x o guion.
valid_acl_perms() { [[ "$1" =~ ^[r-][w-][x-]$ ]]; }

# Configura o retira una ACL de usuario/grupo en una carpeta seleccionada.
# Puede aplicar los cambios al contenido existente o definir permisos heredables.
configure_folder_acl() {
    local directory="$1" kind principal operation dir_perms file_perms='' recursive defaults default_perms='' answer preset
    local entry default_entry
    command -v setfacl >/dev/null 2>&1 && command -v getfacl >/dev/null 2>&1 || {
        fail 'Falta setfacl/getfacl. En Rocky Linux se instalan con: dnf install acl.'
        return
    }
    directory="$(realpath -e -- "$directory")" || { fail 'No se pudo resolver la ruta.'; return; }
    [[ -d "$directory" && ! -L "$directory" ]] || { fail 'Seleccione una carpeta real, no un enlace.'; return; }
    case "$directory" in
        /|/etc|/etc/*|/usr|/usr/*|/bin|/sbin|/lib|/lib/*|/lib64|/root|/root/*|/boot|/boot/*|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/run|/run/*|/var|/var/*)
            fail 'Por seguridad no se permite cambiar ACL de esta ruta del sistema.'
            return
            ;;
    esac

    echo "ACL actuales de $directory:"
    getfacl -cp -- "$directory" || { fail 'No se pudieron leer las ACL.'; return; }
    read -r -p 'Aplicar ACL a [u]suario o [g]rupo: ' kind || return
    case "$kind" in
        u|U)
            kind=u
            read -r -p 'Usuario existente: ' principal || return
            valid_user "$principal" && getent passwd "$principal" >/dev/null || { fail 'El usuario no existe o el nombre no es válido.'; return; }
            ;;
        g|G)
            kind=g
            read -r -p 'Grupo existente: ' principal || return
            valid_group "$principal" && getent group "$principal" >/dev/null || { fail 'El grupo no existe o el nombre no es válido.'; return; }
            ;;
        *) fail 'Elija usuario o grupo.'; return ;;
    esac
    entry="$kind:$principal"
    read -r -p '[a]signar/modificar acceso o [q]uitar ACL: ' operation || return
    case "$operation" in
        q|Q)
            read -r -p '¿Quitar también esta ACL del contenido existente? (s/n): ' recursive || return
            read -r -p '¿Quitar también la ACL predeterminada heredable? (s/n): ' defaults || return
            echo 'Las ACL pueden afectar los permisos efectivos junto con la máscara ACL existente.'
            read -r -p "¿Confirmar quitar la ACL de $principal en $directory? (s/n): " answer || return
            [[ "$answer" =~ ^[sS]$ ]] || { echo 'Operación cancelada.'; return; }
            if [[ "$recursive" =~ ^[sS]$ ]]; then
                find "$directory" -xdev -type d -exec setfacl -x "$entry" -- {} + || { fail 'Falló la retirada en una o más carpetas.'; return; }
                find "$directory" -xdev -type f -exec setfacl -x "$entry" -- {} + || { fail 'Falló la retirada en uno o más archivos.'; return; }
            else
                setfacl -x "$entry" -- "$directory" || { fail 'No se pudo quitar la ACL de la carpeta.'; return; }
            fi
            if [[ "$defaults" =~ ^[sS]$ ]]; then
                if [[ "$recursive" =~ ^[sS]$ ]]; then
                    find "$directory" -xdev -type d -exec setfacl -x "d:$entry" -- {} + || { fail 'Falló la retirada de ACL predeterminadas.'; return; }
                else
                    setfacl -x "d:$entry" -- "$directory" || { fail 'No se pudo quitar la ACL predeterminada.'; return; }
                fi
            fi
            echo 'ACL retirada de la carpeta seleccionada.'
            ;;
        a|A)
            echo 'Permisos disponibles:'
            echo '  1. Solo lectura (puede listar y entrar; no modificar)'
            echo '  2. Lectura y escritura (puede crear, modificar y borrar)'
            echo '  3. Personalizados (elegir permisos rwx)'
            read -r -p 'Seleccione permisos [1-3]: ' preset || return
            case "$preset" in
                1) dir_perms='r-x'; file_perms='r--' ;;
                2) dir_perms='rwx'; file_perms='rw-' ;;
                3)
                    read -r -p 'Permisos para la carpeta [rwx, r-x, rw-, r--]: ' dir_perms || return
                    valid_acl_perms "$dir_perms" || { fail 'Formato inválido; use tres posiciones r/w/x o guion.'; return; }
                    read -r -p 'Permisos para archivos [rwx, r-x, rw-, r--]: ' file_perms || return
                    valid_acl_perms "$file_perms" || { fail 'Formato de archivo inválido.'; return; }
                    ;;
                *) fail 'Seleccione 1, 2 o 3.'; return ;;
            esac
            read -r -p '¿Aplicar también a archivos y subcarpetas existentes? (s/n): ' recursive || return
            read -r -p '¿Hacer que el acceso se herede en nuevos archivos/carpetas? (s/n): ' defaults || return
            if [[ "$defaults" =~ ^[sS]$ ]]; then
                default_perms="$dir_perms"
                [[ "$preset" == 3 ]] && { read -r -p 'Permisos predeterminados para nuevas carpetas/archivos: ' default_perms || return; }
                valid_acl_perms "$default_perms" || { fail 'Permisos predeterminados inválidos.'; return; }
            fi
            echo "Se aplicará $entry en: $directory"
            echo "Carpeta: $dir_perms; archivos: $file_perms${default_perms:+; herencia: $default_perms}"
            echo 'El usuario también necesita permiso de recorrido (x) en las carpetas padre.'
            echo 'La máscara ACL puede cambiar los permisos efectivos de otras entradas ACL.'
            [[ "$recursive" =~ ^[sS]$ ]] && echo 'El cambio alcanzará el contenido existente.'
            read -r -p 'Confirmar cambio de permisos (s/n): ' answer || return
            [[ "$answer" =~ ^[sS]$ ]] || { echo 'Operación cancelada.'; return; }

            if [[ "$recursive" =~ ^[sS]$ ]]; then
                find "$directory" -xdev -type d -exec setfacl -m "$entry:$dir_perms" -- {} + || { fail 'Falló el cambio en una o más carpetas; revise las ACL aplicadas.'; return; }
                find "$directory" -xdev -type f -exec setfacl -m "$entry:$file_perms" -- {} + || { fail 'Falló el cambio en uno o más archivos; revise las ACL aplicadas.'; return; }
            else
                setfacl -m "$entry:$dir_perms" -- "$directory" || { fail 'No se pudo establecer la ACL.'; return; }
            fi
            if [[ "$defaults" =~ ^[sS]$ ]]; then
                if [[ "$recursive" =~ ^[sS]$ ]]; then
                    find "$directory" -xdev -type d -exec setfacl -d -m "$entry:$default_perms" -- {} + || { fail 'Falló la herencia ACL en una o más carpetas.'; return; }
                else
                    setfacl -d -m "$entry:$default_perms" -- "$directory" || { fail 'No se pudo configurar la herencia ACL.'; return; }
                fi
            fi
            echo 'ACL actualizadas.'
            ;;
        *) fail 'Acción no válida.'; return ;;
    esac
    echo 'ACL resultantes de la carpeta seleccionada:'
    getfacl -cp -- "$directory"
}

# Explora el sistema desde /, permite navegar o buscar y elegir una carpeta para ACL.
search_and_configure_folder() {
    local current='/' choice query selected i target
    local -a directories=() matches=()
    while true; do
        current="$(realpath -e -- "$current")" || current='/'
        clear 2>/dev/null || true
        printf '===== EXPLORADOR DE CARPETAS Y PERMISOS =====\nUbicación actual: %s\n\n' "$current"
        mapfile -t directories < <(find "$current" -mindepth 1 -maxdepth 1 -type d ! -xtype l -print 2>/dev/null | sort)
        if ((${#directories[@]})); then
            for i in "${!directories[@]}"; do printf '%2d. %s\n' "$((i+1))" "${directories[$i]##*/}"; done
        else
            echo 'No hay subcarpetas visibles en esta ubicación.'
        fi
        cat <<'EOF'

Escriba un número para entrar, B para buscar, P para subir,
C para configurar permisos de esta carpeta o S para salir.
EOF
        read -r -p 'Acción: ' choice || return
        case "$choice" in
            [0-9]* )
                [[ "$choice" =~ ^[0-9]+$ ]] || { fail 'Use el número de una carpeta.'; pause; continue; }
                selected=$((10#$choice))
                if (( selected >= 1 && selected <= ${#directories[@]} )); then
                    current="${directories[$((selected-1))]}"
                else
                    fail 'Número fuera de la lista.'; pause
                fi
                ;;
            p|P) [[ "$current" == / ]] || current="$(dirname -- "$current")" ;;
            c|C) configure_folder_acl "$current"; pause ;;
            b|B)
                read -r -p "Buscar carpeta por nombre desde $current: " query || return
                [[ "$query" =~ ^[[:alnum:]_.\ -]{1,64}$ ]] || { fail 'Use letras, números, espacios, punto, guion o guion bajo.'; pause; continue; }
                matches=()
                mapfile -t matches < <(find "$current" -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /etc -o -path /usr -o -path /var -o -path /root -o -path /boot \) -prune -o -type d -iname "*$query*" -print 2>/dev/null | sort | head -n 50)
                if ((${#matches[@]} == 0)); then echo 'No se encontraron carpetas.'; pause; continue; fi
                echo "Resultados (máximo 50; ubicación actual: $current):"
                for i in "${!matches[@]}"; do printf '%2d. %s\n' "$((i+1))" "${matches[$i]}"; done
                read -r -p 'Número para abrir esa ubicación (0 cancela): ' selected || return
                [[ "$selected" =~ ^[0-9]+$ ]] || { fail 'Seleccione un número válido.'; pause; continue; }
                selected=$((10#$selected))
                if (( selected >= 1 && selected <= ${#matches[@]} )); then current="${matches[$((selected-1))]}"; fi
                ;;
            s|S|q|Q) echo 'Cerrando el explorador.'; return ;;
            *) fail 'Opción no válida.'; pause ;;
        esac
    done
}

# Verifica privilegios y mantiene el menú principal activo hasta elegir salir.
main() {
    require_root || exit 1
    local option
    while true; do
        clear 2>/dev/null || true
        cat <<'EOF'
===== GESTIÓN DE USUARIOS, GRUPOS Y ACCESOS =====
1. Ver cuentas actuales y sesiones conectadas
2. Ver grupos
3. Crear grupo
4. Borrar grupo
5. Crear usuario (elige un grupo primario existente)
6. Borrar usuario
7. Agregar o quitar usuario de cualquier grupo
8. Buscar carpeta y configurar acceso ACL de usuario/grupo
9. Salir
EOF
        read -r -p 'Seleccione una opción: ' option || break
        case "$option" in
            1) list_users; pause ;;
            2) list_groups; pause ;;
            3) create_group; pause ;;
            4) delete_group; pause ;;
            5) create_user; pause ;;
            6) delete_user; pause ;;
            7) manage_membership; pause ;;
            8) search_and_configure_folder; pause ;;
            9) echo 'Saliendo.'; break ;;
            *) fail 'Opción no válida.'; pause ;;
        esac
    done
}

main "$@"
