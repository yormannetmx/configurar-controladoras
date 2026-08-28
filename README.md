# configurar-controladoras

Script de configuración e instalación para controladoras Raspberry Pi del sistema **deviceqpassv1**. Automatiza, paso a paso e interactivo, todo lo necesario para dejar una Raspberry Pi lista como controladora: usuarios, red, VPN, MySQL, clonado del proyecto, base de datos, reglas USB, cron, Node.js/PM2 y los proyectos de lectura (QR, antena).

## ¿Cómo funciona?

`config-raspberry.sh` es un instalador guiado con menús (usando [gum](https://github.com/charmbracelet/gum)) dividido en **20 pasos numerados**. Cada vez que un paso termina con éxito, su número se guarda en `/var/log/raspberry_config.state`, así que si el script se interrumpe (o el equipo se reinicia, como ocurre después de cambiar el hostname) puede **reanudarse justo donde se quedó** en lugar de repetir todo desde cero.

Al arrancar, el script ofrece un menú:

- **Continuar desde el paso siguiente** al último guardado.
- **Reiniciar desde un paso específico** (útil para volver a configurar solo una parte, ej. la VPN o los proyectos).
- **Empezar de cero**, borrando el progreso guardado.

### Pasos que ejecuta

| # | Qué hace |
|---|----------|
| 2 | Contraseña del usuario `pi` |
| 3 | Contraseña del usuario `root` |
| 4 | Nombre (hostname) de la controladora — **reinicia el equipo** al terminar |
| 6 | VPN (OpenVPN o WireGuard) |
| 7 | Contraseña root de MySQL (`mysql_secure_installation`) |
| 8 | Clona el proyecto `deviceqpassv1` desde Bitbucket |
| 9 | Desactiva `core.filemode` en git |
| 10 | Crea `index.php`, `main.php` y `console.php` a partir de sus `-default` |
| 11 | Configura timezone, `ipVpnLocal` y `url_api` |
| 12 | Replicación MySQL (opcional): server-id, respaldo del maestro y arranque del esclavo |
| 13 | Datos de conexión a la base de datos y migraciones Yii |
| 14 | Permisos de la carpeta `runtime` |
| 15 | Reglas udev para los puertos USB de los lectores |
| 16 | IP estática (opcional) |
| 17 | Tareas cron (reinicio de lectores, procesos Yii, replicación, `slaveRunning1`) |
| 18 | Instala Node.js 6.14 y PM2 si hace falta |
| 19 | Configura proyectos: lectura de QR, lectura por antena (GPIO/USB), antena con sensor |
| 20 | Mensaje final de cierre |

Además, antes de todo, el script:

- **Repara automáticamente los repositorios APT** si detecta una Raspberry Pi OS Buster (EOL), redirigiendo `raspbian.raspberrypi.org` a `legacy.raspbian.org` y deshabilitando el repo de PHP de Sury para buster (ya descontinuado).
- **Instala `gum`** si no está presente (requisito para los menús interactivos).

## Requisitos

- Raspberry Pi con Raspberry Pi OS / Raspbian (probado en Buster y versiones posteriores).
- Acceso a internet para instalar `gum`, clonar repos y actualizar paquetes.
- Un **API token de Bitbucket** con permisos sobre `netmxteam` (reemplaza a los App Passwords, eliminados por Bitbucket). Se solicita por git al clonar los repos `deviceqpassv1`, `nodescreen` y `lecturascarrilwtc`.
- Ejecutarse como **root** (`sudo`).

## Instalación

Clonar este repositorio en la Raspberry Pi:

```bash
git clone https://github.com/yormannetmx/configurar-controladoras.git
cd configurar-controladoras
chmod +x config-raspberry.sh
```

## Ejecución

```bash
sudo ./config-raspberry.sh
```

Seguir las indicaciones en pantalla. Ten a la mano:

- Las contraseñas que quieras asignar a `pi`, `root` y MySQL.
- El nombre que le darás a la controladora (solo letras, números y guion `-`; **no** usar guion bajo `_`).
- Los datos de VPN (si aplica), de la base de datos y de la replicación MySQL (si aplica).
- El API token de Bitbucket para clonar los repositorios privados.

### Reinicio del equipo

Al terminar el **paso 4** (nombre de la controladora), el script reinicia la Raspberry Pi automáticamente para aplicar el hostname. Al volver a encender el equipo, vuelve a ejecutar el mismo comando:

```bash
sudo ./config-raspberry.sh
```

El script detecta el progreso guardado y continúa desde el paso 6 en adelante.

### Reintentar o repetir un paso puntual

Si necesitas reconfigurar solo una parte (por ejemplo, agregar otro proyecto de lectura o cambiar la VPN), ejecuta el script y elige **"Reiniciar desde un paso específico"** en el menú, indicando el número de paso de la tabla de arriba.

## Logs

Todo el proceso queda registrado en `/var/log/raspberry_config.log`, con marca de tiempo por cada paso y los errores encontrados.
