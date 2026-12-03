#!/usr/bin/env bash

# Falla ante errores, variables no definidas o fallos en tuberías (pipes)
set -Eeuo pipefail
# Limita los separadores de palabra a salto de línea y tabulador
IFS=$'\n\t'
umask 077

# Obtiene la ruta absoluta real del directorio donde vive el script
BASE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
CONFIG="${BACKUP_CONFIG:-$BASE/backup.conf}"
MARKER='# FINAL_SHELL_BACKUP_DAILY'
LOCK="$BASE/.backup.lock"

BACKUP_SOURCES=("$BASE/demo/datos_clave")
BACKUP_DIR="$BASE/backups"
REPORT_DIR="$BASE/reportes"
RETENTION_DAYS=14
REPORT_MAIL_TO=""

if [[ -f "$CONFIG" ]]; then
    # Carga configuraciones personalizadas si existe backup.conf
    source "$CONFIG"
fi

usage() {
    cat <<'EOF'
Uso: backup_diario.sh [--instalar-cron|--quitar-cron|--ayuda]
Sin argumentos, crea un respaldo comprimido y un reporte local.
El correo es opcional y requiere REPORT_MAIL_TO y el comando mail/mailx configurado.
EOF
}

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Agrega la tarea diaria a las 02:00 sin duplicar ni borrar otras entradas
install_cron() {
    local current line
    command -v crontab >/dev/null 2>&1 || fail 'crontab no está instalado.'
    current="$(crontab -l 2>/dev/null || true)"
    if grep -Fq "$MARKER" <<<"$current"; then
        echo 'La tarea diaria de este proyecto ya está instalada.'
        return 0
    fi
    line="0 2 * * * /bin/bash \"$BASE/backup_diario.sh\" $MARKER"
    { [[ -z "$current" ]] || printf '%s\n' "$current"; printf '%s\n' "$line"; } | crontab - || fail 'No se pudo actualizar el crontab.'
    echo 'Respaldo diario programado para las 02:00. Se conservaron las demás tareas.'
}

# Elimina solo la tarea del proyecto identificada por su marcador
remove_cron() {
    local current remaining
    command -v crontab >/dev/null 2>&1 || fail 'crontab no está instalado.'
    current="$(crontab -l 2>/dev/null || true)"
    if ! grep -Fq "$MARKER" <<<"$current"; then
        echo 'No hay una tarea diaria de este proyecto.'
        return 0
    fi
    remaining="$(grep -Fv "$MARKER" <<<"$current" || true)"
    if [[ -n "$remaining" ]]; then
        printf '%s\n' "$remaining" | crontab - || fail 'No se pudo retirar la tarea.'
    else
        crontab -r || fail 'No se pudo retirar la tarea.'
    fi
    echo 'Se retiró únicamente la tarea de respaldo de este proyecto.'
}

# Ejecuta validaciones, comprime el respaldo, genera reporte y aplica retención
run_backup() {
    local stamp archive tmp_archive report tmp_report source relative mailer
    local -a archive_paths=()
    [[ ${#BACKUP_SOURCES[@]} -gt 0 ]] || fail 'BACKUP_SOURCES está vacío.'
    [[ "$RETENTION_DAYS" =~ ^[0-9]+$ ]] || fail 'RETENTION_DAYS debe ser un entero no negativo.'
    mkdir -p -- "$BACKUP_DIR" "$REPORT_DIR"
    exec 9>"$LOCK"
    flock -n 9 || fail 'Ya hay otro respaldo en ejecución.'

    for source in "${BACKUP_SOURCES[@]}"; do
        [[ "$source" = /* ]] || fail "La ruta de origen debe ser absoluta: $source"
        [[ -d "$source" && -r "$source" ]] || fail "No existe o no se puede leer el directorio: $source"
        [[ "$source" != / ]] || fail 'Por seguridad no se permite respaldar todo el sistema raíz.'
        case "$BACKUP_DIR/" in "$source/"*) fail 'La carpeta de respaldos no puede estar dentro del origen.';; esac
        relative="${source#/}"
        archive_paths+=("$relative")
    done

    stamp="$(date '+%Y%m%d_%H%M%S')"
    archive="$BACKUP_DIR/respaldo_$stamp.tar.gz"
    tmp_archive="$archive.tmp.$$"
    report="$REPORT_DIR/reporte_$stamp.txt"
    # Escribe en archivo temporal y mueve al final para evitar respaldos corruptos
    tmp_report="$report.tmp.$$"
    if tar -czf "$tmp_archive" -C / -- "${archive_paths[@]}"; then
        mv -- "$tmp_archive" "$archive"
    else
        rm -f -- "$tmp_archive"
        fail 'Falló la compresión; no se publicó un respaldo incompleto.'
    fi

    {
        printf 'REPORTE DE RESPALDO\nFecha: %s\nEstado: COMPLETADO\nArchivo: %s\nTamaño: %s\n' \
            "$(date '+%Y-%m-%d %H:%M:%S %z')" "$archive" "$(du -h -- "$archive" | awk '{print $1}')"
        printf 'Directorios incluidos:\n'
        printf ' - %s\n' "${BACKUP_SOURCES[@]}"
        printf 'Retención configurada: %s días\n' "$RETENTION_DAYS"
    } > "$tmp_report"
    mv -- "$tmp_report" "$report"

    # Borra respaldos más antiguos que los días configurados en retención
    find "$BACKUP_DIR" -maxdepth 1 -type f -name 'respaldo_*.tar.gz' -mtime "+$RETENTION_DAYS" -delete
    echo "Respaldo creado: $archive"
    echo "Reporte guardado: $report"

    }

case "${1:-}" in
    --instalar-cron) install_cron ;;
    --quitar-cron) remove_cron ;;
    --ayuda|-h) usage ;;
    '') run_backup ;;
    *) usage >&2; exit 2 ;;
esac
