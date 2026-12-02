
#!/usr/bin/env bash

# Configuración de seguridad y comportamiento del script
set -Eeuo pipefail
IFS=$'\n\t'
umask 077

# Definición de rutas y variables iniciales
BASE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
INPUT="$BASE/datos_demo/auth.log"
OUTPUT_DIR="$BASE/reportes"
THRESHOLD=5

# Función que muestra las opciones de uso del programa
usage() {
    cat <<EOF
Uso: $(basename "$0") [--archivo RUTA] [--umbral N] [--salida DIRECTORIO]
Analiza registros de autenticación; por defecto usa el log ficticio incluido.
Detecta fallos SSH, usuarios inexistentes, fallos de sudo y posible fuerza bruta.
EOF
}

# Función para mostrar errores y finalizar la ejecución
fail() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

# Procesamiento de argumentos introducidos desde la terminal
while (($#)); do
    case "$1" in
        --archivo) (($# >= 2)) || fail 'Falta la ruta después de --archivo.'; INPUT=$2; shift 2 ;;
        --umbral) (($# >= 2)) || fail 'Falta el valor después de --umbral.'; THRESHOLD=$2; shift 2 ;;
        --salida) (($# >= 2)) || fail 'Falta el directorio después de --salida.'; OUTPUT_DIR=$2; shift 2 ;;
        --ayuda|-h) usage; exit 0 ;;
        *) usage >&2; fail "Opción desconocida: $1" ;;
    esac
done

# Validación del archivo de entrada y del umbral establecido
[[ -f "$INPUT" && -r "$INPUT" ]] || fail "El log no existe o no es legible: $INPUT"
[[ "$THRESHOLD" =~ ^[0-9]+$ ]] && ((THRESHOLD >= 2 && THRESHOLD <= 10000)) || fail 'El umbral debe ser un entero entre 2 y 10000.'

# Comprobación de que AWK esté instalado
command -v awk >/dev/null 2>&1 || fail 'Se requiere awk.'

# Creación y normalización del directorio donde se guardarán los reportes
mkdir -p -- "$OUTPUT_DIR"
OUTPUT_DIR="$(cd -- "$OUTPUT_DIR" && pwd -P)"

# Generación del nombre del reporte y creación de un archivo temporal
STAMP="$(date '+%Y%m%d_%H%M%S')"
REPORT="$OUTPUT_DIR/alertas_$STAMP.txt"
TMP="$(mktemp "$OUTPUT_DIR/.alertas.XXXXXX")"

# Elimina el archivo temporal si el programa termina inesperadamente
trap 'rm -f -- "$TMP"' EXIT

# Generación del encabezado y análisis de los registros mediante AWK
{
    printf 'MONITOREO DE LOGS\nFecha de análisis: %s\nArchivo: %s\nUmbral fuerza bruta: %s fallos SSH por IP\n\n' \
        "$(date '+%Y-%m-%d %H:%M:%S %z')" "$(realpath -- "$INPUT")" "$THRESHOLD"

    printf 'Se detectan: fallos de contraseña SSH, usuarios SSH inexistentes y fallos de autenticación sudo.\n'
    printf 'La regla de fuerza bruta cuenta fallos SSH por IP dentro del archivo analizado.\n\n'
    printf 'EVENTOS\n'

    # AWK procesa cada línea del archivo y detecta eventos sospechosos
    awk -v threshold="$THRESHOLD" '

        # Configuración inicial de AWK: separador de campos y encabezado
        BEGIN {
            FS=" "
            print "Fecha/hora | Tipo | Origen | Detalle"
        }

        # Procesamiento individual de cada registro del log
        {
            # Extracción de la fecha y hora del registro
            timestamp=$1 " " $2 " " $3

            # Valor predeterminado cuando no se encuentra una IP
            ip="sin_ip"

            # Búsqueda y extracción de la dirección IP de origen
            if (match($0, /from [0-9][0-9.]*[0-9]/)) {
                ip=substr($0, RSTART+5, RLENGTH-5)
            }

            # Detección de intentos fallidos de autenticación SSH
            if (index($0, "Failed password") > 0) {
                fallos[ip]++
                print timestamp " | SSH_AUTH_FAILURE | " ip " | " $0
                total++

            # Detección de intentos de acceso con usuarios inexistentes
            } else if (index($0, "Invalid user") > 0) {
                print timestamp " | SSH_INVALID_USER | " ip " | " $0
                total++

            # Detección de fallos de autenticación relacionados con sudo
            } else if (index($0, "sudo") > 0 && (index($0, "authentication failure") > 0 || index($0, "incorrect password") > 0)) {
                print timestamp " | SUDO_AUTH_FAILURE | " ip " | " $0
                total++
            }
        }

        # Ejecución final cuando AWK termina de leer el archivo
        END {

            # Revisión de los fallos SSH acumulados por cada dirección IP
            for (ip in fallos) {

                # Comparación del número de fallos con el umbral configurado
                if (fallos[ip] >= threshold) {

                    # Generación de una alerta de posible fuerza bruta
                    print "ALERTA | SSH_POSSIBLE_BRUTE_FORCE | " ip " | " fallos[ip] " fallos SSH; umbral=" threshold
                    alertas++
                }
            }

            # Mensaje cuando no se encuentran eventos sospechosos
            if (total == 0)
                print "Sin eventos críticos en el archivo analizado."

            # Resumen estadístico de los eventos y alertas detectados
            printf "\nTotal de registros de evento: %d\nAlertas de posible fuerza bruta: %d\n", total, alertas
        }

    ' "$INPUT"

# Redirección de todos los resultados al archivo temporal
} > "$TMP"

# Trasladar el archivo temporal al reporte definitivo
mv -- "$TMP" "$REPORT"

# Desactivar la eliminación automática porque el temporal ya fue movido
trap - EXIT

# Mostrar el contenido del reporte en la terminal
cat -- "$REPORT"

# Informar la ubicación donde se guardó el reporte
printf '\nRegistro guardado en: %s\n' "$REPORT"
