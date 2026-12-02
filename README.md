# Proyecto final de Shell Scripting

El proyecto reúne tres alternativas solicitadas por el equipo: respaldo diario, monitoreo de logs de autenticación y gestión de usuarios, grupos y accesos a carpetas. Cada solución está aislada en su carpeta para que pueda demostrarse y configurarse de forma independiente.

## Contenido

- `backup/backup_diario.sh`: crea un archivo tar.gz, un reporte local, aplica retención y ofrece instalar o retirar únicamente su entrada de cron (02:00 diario).
- `log_monitor/monitor_logs.sh`: detecta fallos SSH, usuarios SSH inexistentes y fallos de autenticación sudo. Señala posible fuerza bruta al alcanzar el umbral por IP dentro del archivo analizado.
- `log_monitor/datos_demo/auth.log`: log ficticio para demostración; usa rangos IP reservados para ejemplos.
- `user_management/gestor_usuarios.sh`: menú interactivo para listar cuentas con sus grupos, crear/borrar grupos, crear/borrar usuarios, agregar/quitar usuarios de cualquier grupo y buscar carpetas para configurar permisos ACL.

## Ejecución rápida

```bash
bash backup/backup_diario.sh
bash log_monitor/monitor_logs.sh
sudo bash user_management/gestor_usuarios.sh
```

El log de prueba es el valor predeterminado del monitor. Para analizar otro archivo:

```bash
bash log_monitor/monitor_logs.sh --archivo /var/log/secure --umbral 5
```

Rocky Linux suele usar `/var/log/secure`; Ubuntu/Debian suelen usar `/var/log/auth.log`. El usuario que ejecuta el monitor necesita permiso de lectura. Los reportes de alertas se guardan en `log_monitor/reportes/`, junto al script.

## Configuración del respaldo

Copie `backup/backup.conf.example` como `backup/backup.conf` y cambie `BACKUP_SOURCES` por los directorios que el equipo autorice como críticos. El ejemplo apunta a datos ficticios dentro del proyecto para evitar copiar información del sistema durante la demostración. La salida está fuera del origen de muestra. Los respaldos y sus reportes se guardan junto al script, en `backup/backups/` y `backup/reportes/`.

El correo es opcional y requiere un destinatario en `REPORT_MAIL_TO` y un servicio `mailx`/`mail` configurado en la VM. Si no se configura, el reporte queda guardado localmente y el script lo informa; no envía datos a ningún destino externo. Sin configuración personalizada, el respaldo y reporte también se guardan en subcarpetas junto al script.

Para programar a diario a las 02:00, ejecute `bash backup/backup_diario.sh --instalar-cron`. Para quitar solo esa entrada del proyecto: `bash backup/backup_diario.sh --quitar-cron`. El script conserva las otras líneas del crontab. La tarea no se instala automáticamente.

## Usuarios, grupos y permisos de carpetas

El script requiere root, muestra los grupos de cada cuenta y confirma las operaciones destructivas. La opción 7 agrega o quita un usuario de cualquier grupo existente; avisa que grupos como `wheel`, `sudo` y `docker` pueden conceder privilegios elevados. No permite quitar desde esa opción el grupo primario del usuario.

La opción 8 busca carpetas por nombre desde una ruta inicial y permite conceder, modificar o retirar una ACL para un usuario o grupo. Puedes definir permisos separados para carpetas y archivos existentes, aplicar el cambio al contenido existente y establecer permisos predeterminados para nuevos elementos. Al retirar una ACL se puede incluir el contenido actual y las reglas heredables. Los cambios se muestran antes de confirmarlos. Por seguridad se excluyen carpetas críticas del sistema. Se requieren `setfacl` y `getfacl`; en Rocky Linux se instalan con `dnf install acl`.

En una carpeta, `r` permite listar, `w` crear o borrar entradas y `x` acceder/atravesarla. En archivos, `r` lee el contenido, `w` lo modifica y `x` lo ejecuta. Las ACL se aplican a la carpeta elegida; los archivos existentes solo cambian si se confirma el modo recursivo. Los permisos predeterminados rigen elementos nuevos creados dentro de esa carpeta. También puede ser necesario permitir `x` en las carpetas padre para que el usuario llegue a la ruta. La máscara ACL limita los permisos efectivos y puede afectar otras entradas ACL; el menú avisa y muestra el resultado con `getfacl`.

El gestor no se ejecuta con acciones de escritura durante las pruebas automáticas para evitar cambiar cuentas o permisos reales. Antes de la exposición, pruebe esas funciones en una VM o con cuentas y carpetas de demostración aprobadas.

## Log de demostración

El archivo de demostración contiene cinco fallos SSH de una IP, un intento con usuario inexistente, un fallo sudo y un acceso correcto. Con umbral 5 deben aparecer los eventos de autenticación y una alerta de posible fuerza bruta; el acceso correcto no se marca como evento crítico.

## Límites de configuración antes del uso real

El equipo aún debe confirmar qué carpetas de producción son críticas y, si exige correo electrónico, cuál es el destinatario y qué servidor de correo usar. El umbral de fuerza bruta se puede cambiar con `--umbral`. La periodicidad del monitor se documenta para una ejecución manual o cron del administrador; el respaldo incluye su propia opción segura de cron diario.
