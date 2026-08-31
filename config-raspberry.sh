#!/bin/bash

# Configuracion de controladoras Raspberry Pi
# (instalador de dispositivo; no instala monitoreo externo)

LOG_FILE="/var/log/raspberry_config.log"
STATE_FILE="/var/log/raspberry_config.state"

# Buster (Debian 10) esta EOL: raspbian.raspberrypi.org dejo de servir el
# repo principal de buster y packages.sury.org borro sus paquetes de buster.
# Sin esto, cualquier "apt-get update" falla y bloquea el resto del script.
fix_apt_sources_buster() {
    command -v apt-get >/dev/null 2>&1 || return 0

    local SOURCES_LIST="/etc/apt/sources.list"
    local BACKUP_SUFFIX=".pre-fix-buster.bak"

    # Repo principal de Raspbian: apuntar a la mirror legacy que si sirve buster
    if [ -f "$SOURCES_LIST" ] && grep -q "raspbian\.raspberrypi\.org/raspbian" "$SOURCES_LIST" \
        && ! grep -q "legacy\.raspbian\.org" "$SOURCES_LIST"; then
        echo "Repo de Raspbian (buster) caido. Apuntando a legacy.raspbian.org..."
        cp "$SOURCES_LIST" "${SOURCES_LIST}${BACKUP_SUFFIX}" 2>/dev/null || true
        sed -i -E 's#https?://raspbian\.raspberrypi\.org/raspbian#https://legacy.raspbian.org/raspbian#g' "$SOURCES_LIST"
    fi

    # Repo de PHP (Sury): no existe mirror gratuito para buster (EOL), se deshabilita
    # para no bloquear apt-get update. Si se necesita PHP nuevo, migrar de SO o usar
    # PHP LTS de Freexian (pago).
    local f
    for f in /etc/apt/sources.list.d/*.list; do
        [ -f "$f" ] || continue
        if grep -q "packages\.sury\.org" "$f" 2>/dev/null \
            && grep -q "buster" "$f" 2>/dev/null \
            && ! grep -qE "^[[:space:]]*#.*packages\.sury\.org" "$f"; then
            echo "Repo de PHP (Sury) para buster descontinuado. Deshabilitando $f..."
            cp "$f" "${f}${BACKUP_SUFFIX}" 2>/dev/null || true
            sed -i -E '/packages\.sury\.org/ s/^([^#])/#\1/' "$f"
        fi
    done
}

ensure_gum() {
    if command -v gum >/dev/null 2>&1; then
        return 0
    fi

    echo "gum no esta instalado. Intentando instalar..."
    if command -v apt-get >/dev/null 2>&1; then
        # Si dpkg quedo a medias (corte de luz, Ctrl+C, etc.), reparar antes de apt
        if ! dpkg --audit >/dev/null 2>&1 || [ -d /var/lib/dpkg/updates ] && ls /var/lib/dpkg/updates/* >/dev/null 2>&1; then
            echo "Reparando estado de dpkg..."
            dpkg --configure -a || true
        fi
        dpkg --configure -a || true

        apt-get update -qq
        apt-get install -y curl gnupg ca-certificates || {
            echo "Fallo apt. Ejecute manualmente:"
            echo "  sudo dpkg --configure -a"
            echo "  sudo apt-get install -f -y"
            echo "Y vuelva a lanzar este script."
            exit 1
        }
        mkdir -p /etc/apt/keyrings
        curl -fsSL https://repo.charm.sh/apt/gpg.key | gpg --dearmor -o /etc/apt/keyrings/charm.gpg
        echo "deb [signed-by=/etc/apt/keyrings/charm.gpg] https://repo.charm.sh/apt/ * *" > /etc/apt/sources.list.d/charm.list
        # No usar && aqui: apt-get update devuelve error si CUALQUIER repo falla
        # (p.ej. repos de buster/sury ya descontinuados), aunque el repo de charm
        # se haya descargado bien. Eso bloqueaba la instalacion de gum.
        apt-get update -qq || true
        apt-get install -y gum
    elif command -v brew >/dev/null 2>&1; then
        brew install gum
    else
        echo "No se pudo instalar gum automaticamente. Instalelo y vuelva a ejecutar."
        exit 1
    fi

    if ! command -v gum >/dev/null 2>&1; then
        echo "gum sigue sin estar disponible."
        echo "Pruebe:"
        echo "  sudo dpkg --configure -a"
        echo "  sudo apt-get install -f -y"
        echo "  sudo apt-get install -y gum"
        exit 1
    fi
}

log_message() {
    local msg="$1"
    gum style --foreground 10 "[$(date '+%Y-%m-%d %H:%M:%S')] $msg"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $msg" >> "$LOG_FILE"
}

log_error() {
    local msg="$1"
    gum style --foreground 9 "$msg"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: $msg" >> "$LOG_FILE"
}

ask_input() {
    local value=""
    while [ -z "$value" ]; do
        value=$(gum input --placeholder "$1")
        [ -n "$value" ] || gum style --foreground 9 "Este dato es obligatorio."
    done
    printf '%s' "$value"
}

ask_password() {
    local value=""
    while [ -z "$value" ]; do
        value=$(gum input --password --placeholder "$1")
        [ -n "$value" ] || gum style --foreground 9 "Este dato es obligatorio."
    done
    printf '%s' "$value"
}

# Bitbucket elimino los App Passwords (CHANGE-3222, junio 2026). El reemplazo
# es un API token CON SCOPES: se usa "x-bitbucket-api-token-auth" como usuario
# y el token como contrasena cuando git lo pida (no se guarda en la URL).
# clone_bitbucket_repo "netmxteam/repo.git" "/ruta/destino"
clone_bitbucket_repo() {
    local REPO_PATH="$1"
    local DEST="$2"
    git clone "https://x-bitbucket-api-token-auth@bitbucket.org/${REPO_PATH}" "$DEST"
}

ask_confirm() {
    gum confirm "$1"
}

pause_continue() {
    gum confirm "Continuar?" --default=true || true
}

save_state() {
    echo "$1" > "$STATE_FILE"
}

get_last_state() {
    if [ -f "$STATE_FILE" ]; then
        cat "$STATE_FILE"
    else
        echo "0"
    fi
}

seleccionar_puerto_usb() {
    local NOMBRE_DISPOSITIVO="$1"
    local __RESULTVAR=$2
    local SELECCION
    local OPCION
    local PUERTOS

    while true; do
        gum style --bold "Puertos USB para: $NOMBRE_DISPOSITIVO"
        mapfile -t PUERTOS < <(ls /dev/usb* 2>/dev/null | xargs -n1 basename 2>/dev/null)

        if [ ${#PUERTOS[@]} -eq 0 ]; then
            SELECCION=$(ask_input "No hay /dev/usb*. Escriba el nombre (ej: usbsupizq)")
            [ -n "$SELECCION" ] && break
            continue
        fi

        OPCION=$(gum choose --header "Seleccione puerto para $NOMBRE_DISPOSITIVO" \
            "${PUERTOS[@]}" "Re-escanear puertos" "Escribir nombre manualmente")

        case "$OPCION" in
            "Re-escanear puertos")
                continue
                ;;
            "Escribir nombre manualmente")
                SELECCION=$(ask_input "Nombre del puerto (ej: usbsupizq)")
                [ -n "$SELECCION" ] && break
                ;;
            "")
                continue
                ;;
            *)
                SELECCION="$OPCION"
                break
                ;;
        esac
    done

    eval $__RESULTVAR="'$SELECCION'"
}

if [ "$EUID" -ne 0 ]; then
    echo "Por favor, ejecute el script como root (sudo)"
    exit 1
fi

fix_apt_sources_buster
ensure_gum

touch "$LOG_FILE" 2>/dev/null || true
LAST_STATE=$(get_last_state | tr -d '[:space:]')
LAST_STATE=${LAST_STATE:-0}
if ! [[ "$LAST_STATE" =~ ^[0-9]+$ ]]; then
    log_error "Estado invalido en $STATE_FILE: '$LAST_STATE'. Borre el archivo para reiniciar."
    exit 1
fi

gum style --border rounded --padding "0 2" --border-foreground 212 \
    "Configuracion Raspberry Pi (controladora)" \
    "Estado actual: $LAST_STATE  |  $STATE_FILE"

MENU_OPCION=$(gum choose --header "Que desea hacer?" \
    "Continuar desde el paso $((LAST_STATE + 1))" \
    "Reiniciar desde un paso especifico" \
    "Empezar de cero (borra el progreso guardado)")

case "$MENU_OPCION" in
    "Reiniciar desde un paso especifico")
        gum style --foreground 11 \
            "2  Contrasena usuario pi" \
            "3  Contrasena usuario root" \
            "4  Nombre de la controladora (reinicia el equipo)" \
            "6  VPN" \
            "7  MySQL root" \
            "8  Clonar proyecto deviceqpassv1" \
            "9  Filemode git" \
            "10 Archivos de configuracion" \
            "11 Timezone / ipVpnLocal / url_api" \
            "12 Replicacion MySQL" \
            "13 Base de datos + migraciones" \
            "14 Runtime" \
            "15 Reglas USB" \
            "16 IP estatica" \
            "17 Cron" \
            "18 Node.js / PM2" \
            "19 Proyectos (QR/antena)" \
            "20 Mensaje final"
        while true; do
            NUEVO_PASO=$(ask_input "Numero de paso desde el cual reiniciar (2-20)")
            if [[ "$NUEVO_PASO" =~ ^[0-9]+$ ]] && [ "$NUEVO_PASO" -ge 2 ] && [ "$NUEVO_PASO" -le 20 ]; then
                break
            fi
            log_error "Numero de paso invalido: '$NUEVO_PASO'. Use un numero entre 2 y 20."
        done
        LAST_STATE=$((NUEVO_PASO - 1))
        save_state "$LAST_STATE"
        log_message "Reiniciando manualmente desde el paso $NUEVO_PASO"
        ;;
    "Empezar de cero (borra el progreso guardado)")
        LAST_STATE=0
        save_state "0"
        log_message "Progreso reiniciado. Empezando desde el principio."
        ;;
    *)
        : # Continuar desde el ultimo estado, sin cambios
        ;;
esac

log_message "Reanudando desde estado $LAST_STATE"

# Tras el reboot del hostname (estado 5), vuelva a ejecutar este mismo script.

# Paso 2: Cambiar contraseña usuario pi
if [ "$LAST_STATE" -lt "2" ]; then
    log_message "Paso 2: Configurando contraseña para usuario pi"
    PI_PASSWORD=$(ask_password "Contrasena usuario pi")
    PI_PASSWORD_CONFIRM=$(ask_password "Confirmar contrasena pi")

    if [ "$PI_PASSWORD" = "$PI_PASSWORD_CONFIRM" ]; then
        echo "pi:$PI_PASSWORD" | chpasswd
        save_state "2"
    else
        log_error "Las contraseñas no coinciden"
        exit 1
    fi
fi

# Paso 3: Cambiar contraseña usuario root
if [ "$LAST_STATE" -lt "3" ]; then
    log_message "Paso 3: Configurando contraseña para usuario root"
    ROOT_PASSWORD=$(ask_password "Contrasena usuario root")
    ROOT_PASSWORD_CONFIRM=$(ask_password "Confirmar contrasena root")

    if [ "$ROOT_PASSWORD" = "$ROOT_PASSWORD_CONFIRM" ]; then
        echo "root:$ROOT_PASSWORD" | chpasswd
        save_state "3"
    else
        log_error "Las contraseñas no coinciden"
        exit 1
    fi
fi

# Hostname valido: letras, numeros y guion (-). NO se permite guion bajo (_).
validar_hostname() {
    local name="$1"
    if [ -z "$name" ]; then
        return 1
    fi
    if [ "${#name}" -gt 63 ]; then
        return 1
    fi
    # Solo a-z A-Z 0-9 y guion; no empezar/terminar con guion
    if [[ ! "$name" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$ ]]; then
        return 1
    fi
    return 0
}

aplicar_hostname() {
    local NEW_NAME="$1"
    local OLD_NAME
    OLD_NAME=$(hostname 2>/dev/null | tr -d '[:space:]')
    [ -z "$OLD_NAME" ] && OLD_NAME="raspberrypi"

    # /etc/hostname
    printf '%s\n' "$NEW_NAME" > /etc/hostname

    # /etc/hosts: actualizar 127.0.1.1 (Debian/Raspberry Pi OS) y residuales del nombre viejo
    if [ ! -f /etc/hosts ]; then
        printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n' "$NEW_NAME" > /etc/hosts
    else
        if grep -qE '^127\.0\.1\.1[[:space:]]' /etc/hosts; then
            sed -i -E "s/^127\\.0\\.1\\.1[[:space:]].*/127.0.1.1\t${NEW_NAME}/" /etc/hosts
        else
            printf '127.0.1.1\t%s\n' "$NEW_NAME" >> /etc/hosts
        fi
        # Sustituir ocurrencias del hostname anterior (no solo "raspberrypi")
        if [ -n "$OLD_NAME" ] && [ "$OLD_NAME" != "$NEW_NAME" ]; then
            sed -i "s/\\b${OLD_NAME}\\b/${NEW_NAME}/g" /etc/hosts 2>/dev/null || \
                sed -i "s/${OLD_NAME}/${NEW_NAME}/g" /etc/hosts
        fi
        sed -i "s/\\braspberrypi\\b/${NEW_NAME}/g" /etc/hosts 2>/dev/null || \
            sed -i "s/raspberrypi/${NEW_NAME}/g" /etc/hosts
    fi

    # Aplicar en caliente si hay systemd
    if command -v hostnamectl >/dev/null 2>&1; then
        hostnamectl set-hostname "$NEW_NAME" || true
    else
        hostname "$NEW_NAME" 2>/dev/null || true
    fi

    # Verificar
    local file_host hosts_line
    file_host=$(tr -d '[:space:]' < /etc/hostname)
    hosts_line=$(grep -E '^127\.0\.1\.1[[:space:]]' /etc/hosts || true)

    if [ "$file_host" != "$NEW_NAME" ]; then
        log_error "No se pudo escribir /etc/hostname (quedo: '$file_host')"
        return 1
    fi
    if ! echo "$hosts_line" | grep -q "$NEW_NAME"; then
        log_error "No quedo el nombre en /etc/hosts linea 127.0.1.1:"
        log_error "$hosts_line"
        return 1
    fi

    gum style --foreground 10 "Hostname OK: /etc/hostname=$file_host"
    gum style --foreground 10 "hosts: $hosts_line"
    return 0
}

# Paso 4: Cambiar nombre de la controladora
if [ "$LAST_STATE" -lt "4" ]; then
    log_message "Paso 4: Configurando nombre de la controladora"
    gum style --foreground 11 "Reglas: solo letras, numeros y guion (-). Ejemplo: controladora-qpass"
    gum style --foreground 11 "NO use guion bajo (_): Linux no lo acepta en hostname."

    while true; do
        CONTROLLER_NAME=$(ask_input "Nombre de la controladora (use - no _)")
        # Si pegaron _, ofrecer convertir a -
        if [[ "$CONTROLLER_NAME" == *"_"* ]]; then
            SUGGESTED="${CONTROLLER_NAME//_/-}"
            gum style --foreground 9 "El guion bajo (_) no es valido en hostname."
            if ask_confirm "Usar en su lugar: $SUGGESTED ?"; then
                CONTROLLER_NAME="$SUGGESTED"
            else
                continue
            fi
        fi
        if validar_hostname "$CONTROLLER_NAME"; then
            break
        fi
        log_error "Nombre invalido: '$CONTROLLER_NAME'. Use solo a-z, 0-9 y guion (-) entremedio."
    done

    if ! aplicar_hostname "$CONTROLLER_NAME"; then
        log_error "Fallo al aplicar el nombre. No se reinicia; corrija e intente de nuevo."
        exit 1
    fi

    save_state "4"

    log_message "Paso 5: Reiniciando para aplicar el nombre. Luego: sudo ./config-raspberry.sh"
    save_state "5"
    gum style --foreground 11 "Reiniciando ahora. Al volver, ejecute el script otra vez con sudo."
    sleep 2
    reboot
fi

# Paso 6: Configuración de VPN
if [ "$LAST_STATE" -lt "6" ]; then
    log_message "Paso 6: Configuración de VPN"
    if ask_confirm "Desea configurar una VPN en este equipo?"; then
        TIPO_VPN=$(gum choose --header "Tipo de VPN" "OpenVPN" "WireGuard")
        if [ "$TIPO_VPN" = "OpenVPN" ]; then
            # OpenVPN
            VPN_DIR="/etc/openvpn"
            CONF_FILE="$VPN_DIR/cliente.conf"
            KEY_FILE="$VPN_DIR/cliente.key"

            mkdir -p "$VPN_DIR"

            gum style --foreground 11 "Se abrira nano para OpenVPN (cliente.conf). Guarde y cierre al terminar."
            nano "$CONF_FILE"
            echo "Configuración guardada en $CONF_FILE"

            gum style --foreground 11 "Se abrira nano para la llave (cliente.key). Guarde y cierre al terminar."
            nano "$KEY_FILE"
            echo "Llave guardada en $KEY_FILE"

            chmod 600 "$KEY_FILE"

            systemctl enable openvpn@cliente --now
            if [ $? -eq 0 ]; then
                echo "OpenVPN cliente habilitado y arrancado correctamente."
            else
                echo "Hubo un error al habilitar OpenVPN cliente."
            fi
        elif [ "$TIPO_VPN" = "WireGuard" ]; then
            # WireGuard
            WG_DIR="/etc/wireguard"
            WG_CONF="$WG_DIR/wg0.conf"

            mkdir -p "$WG_DIR"

            gum style --foreground 11 "Se abrira nano para WireGuard (wg0.conf). Guarde y cierre al terminar."
            nano "$WG_CONF"
            echo "Configuración guardada en $WG_CONF"

            chmod 600 "$WG_CONF"

            systemctl enable wg-quick@wg0 --now
            if [ $? -eq 0 ]; then
                echo "WireGuard wg0 habilitado y arrancado correctamente."
            else
                echo "Hubo un error al habilitar WireGuard wg0."
            fi
        else
            log_error "Opcion de VPN no valida."
        fi
    fi
    save_state "6"
fi

# Paso 7: Configurar MySQL
if [ "$LAST_STATE" -lt "7" ]; then
    log_message "Paso 7: Configurando MySQL"

    # La contrasena de root es opcional (Enter la deja vacia). Si no coinciden
    # al confirmar, se vuelve a preguntar en vez de abortar el instalador.
    while true; do
        MYSQL_PASSWORD=$(gum input --password --placeholder "Contrasena MySQL root (Enter para dejarla vacia)")
        if [ -z "$MYSQL_PASSWORD" ]; then
            break
        fi
        MYSQL_PASSWORD_CONFIRM=$(gum input --password --placeholder "Confirmar contrasena MySQL")
        if [ "$MYSQL_PASSWORD" = "$MYSQL_PASSWORD_CONFIRM" ]; then
            break
        fi
        log_error "Las contraseñas no coinciden. Intente de nuevo."
    done

    # Usado mas adelante (Paso 12) para conectar como root sin forzar -p vacio,
    # que haria que mysql pida la contrasena de forma interactiva y cuelgue el script.
    if [ -n "$MYSQL_PASSWORD" ]; then
        MYSQL_ROOT_AUTH=(-p"$MYSQL_PASSWORD")
    else
        MYSQL_ROOT_AUTH=()
    fi

    mysql_secure_installation <<EOF

$MYSQL_PASSWORD
y
y
y
y
y
EOF
    save_state "7"
fi

# Paso 8: Clonar proyecto
if [ "$LAST_STATE" -lt "8" ]; then
    log_message "Paso 8: Clonando proyecto deviceqpassv1"
    if ! clone_bitbucket_repo "netmxteam/deviceqpassv1.git" /var/www/html/deviceqpassv1; then
        log_error "Fallo al clonar deviceqpassv1. Revise el API token y vuelva a ejecutar el script."
        exit 1
    fi
    save_state "8"
fi

# Paso 9: Configurar filemode
if [ "$LAST_STATE" -lt "9" ]; then
    log_message "Paso 9: Configurando filemode en git"
    cd /var/www/html/deviceqpassv1
    git config core.filemode false
    save_state "9"
fi

# Paso 10: Crear archivos de configuración
if [ "$LAST_STATE" -lt "10" ]; then
    log_message "Paso 10: Creando archivos de configuración"
    cd /var/www/html/deviceqpassv1
    cp -avRf /var/www/html/deviceqpassv1/index-default.php /var/www/html/deviceqpassv1/index.php
    cp -avRf /var/www/html/deviceqpassv1/protected/config/main-default.php /var/www/html/deviceqpassv1/protected/config/main.php
    cp -avRf /var/www/html/deviceqpassv1/protected/config/console-default.php /var/www/html/deviceqpassv1/protected/config/console.php
    save_state "10"
fi

# Paso 11: Configurar timezone, ipVpnLocal y url_api en console.php
if [ "$LAST_STATE" -lt "11" ]; then
    log_message "Paso 11: Configurando timezone, ipVpnLocal y url_api en console.php"

    # Cambiar timezone en main.php y console.php
    sed -i "s/'timeZone'.*/'timeZone' => 'Etc\/GMT+6',/" /var/www/html/deviceqpassv1/protected/config/main.php
    sed -i "s/'timeZone'.*/'timeZone' => 'Etc\/GMT+6',/" /var/www/html/deviceqpassv1/protected/config/console.php

    IP_API=$(ask_input "IP VPN o IP local para ipVpnLocal")
    sed -i "s/'ipVpnLocal' => '[^']*'/'ipVpnLocal' => '$IP_API'/" /var/www/html/deviceqpassv1/protected/config/console.php

    SUBDOMINIO_API=$(ask_input "Subdominio url_api (solo subdominio, sin .qpass.mx)")
    sed -i "s|'url_api' => 'https://\*\.qpass\.mx/index\.php/api/'|'url_api' => 'https://$SUBDOMINIO_API.qpass.mx/index.php/api/'|" /var/www/html/deviceqpassv1/protected/config/console.php
        
    save_state "11"
fi

# Paso 12: Configurar replicación MySQL
if [ "$LAST_STATE" -lt "12" ]; then
    log_message "Paso 12: Configurando replicación MySQL"
    if ask_confirm "Desea configurar la replicacion MySQL?"; then
        REPLICA_ID=$(ask_input "Server ID (ej: 2018)")
        DB_REPLICA=$(ask_input "Nombre de la BD a replicar")

        # Escribir la configuración al final del archivo 50-server.cnf
        cat >> /etc/mysql/mariadb.conf.d/50-server.cnf <<EOF

# --- Configuración de replicación automática ---
server-id=$REPLICA_ID
replicate-do-db=$DB_REPLICA
replicate-ignore-table=$DB_REPLICA.pendientes
replicate-ignore-table=$DB_REPLICA.yiisession
replicate-ignore-table=$DB_REPLICA.bitacora_conexion
replicate-ignore-table=$DB_REPLICA.bitacora_conexion2
replicate-ignore-table=$DB_REPLICA.invitacionesQR
replicate-ignore-table=$DB_REPLICA.invitaciones_gral
replicate-ignore-table=$DB_REPLICA.invitaciones_oneTime
replicate-ignore-table=$DB_REPLICA.reporte_gral
replicate-ignore-table=$DB_REPLICA.table_1
replicate-ignore-table=$DB_REPLICA.table_2
replicate-ignore-table=$DB_REPLICA.table_3
replicate-ignore-table=$DB_REPLICA.table_4
replicate-ignore-table=$DB_REPLICA.top_anfitrion
replicate-ignore-table=$DB_REPLICA.top_residencias
replicate-ignore-table=$DB_REPLICA.visitante_frecuente
replicate-ignore-table=$DB_REPLICA.pendientes_bitacora_entradas
replicate-ignore-table=$DB_REPLICA.aperturas_barrera_local
replicate-ignore-table=$DB_REPLICA.bitacoraAccesos
# --- Fin configuración de replicación automática ---

EOF

        echo "Configuración de replicación agregada a /etc/mysql/mariadb.conf.d/50-server.cnf"
        echo "Reiniciando el servicio de MariaDB..."
        systemctl restart mariadb
        if [ $? -ne 0 ]; then
            echo "Error al reiniciar MariaDB. Por favor, revisa la configuración."
            pause_continue
        fi

        # Solicitar datos para la replicación
        REPL_USER=$(ask_input "Usuario de replicacion")
        REPL_PASS=$(ask_password "Contrasena de replicacion")
        MASTER_HOST=$(ask_input "Host/IP del servidor maestro")
        MASTER_LOG_FILE=$(ask_input "Log binario maestro (ej: mysql-bin.000001)")
        MASTER_LOG_POS=$(ask_input "Posicion del log (ej: 154)")

        # Configurar replicación, crear base de datos y asignar permisos en una sola entrada
        echo "Configurando replicación, creando base de datos y asignando permisos a root@localhost..."
        mysql -uroot "${MYSQL_ROOT_AUTH[@]}" <<EOF
CHANGE MASTER TO
  MASTER_HOST='$MASTER_HOST',
  MASTER_USER='$REPL_USER',
  MASTER_PASSWORD='$REPL_PASS',
  MASTER_LOG_FILE='$MASTER_LOG_FILE',
  MASTER_LOG_POS=$MASTER_LOG_POS;
CREATE DATABASE IF NOT EXISTS $DB_REPLICA CHARACTER SET utf8 COLLATE utf8_general_ci;
GRANT ALL ON $DB_REPLICA.* TO 'root'@'localhost' IDENTIFIED BY '$MYSQL_PASSWORD';
GRANT RELOAD, PROCESS, REPLICATION SLAVE, REPLICATION CLIENT ON *.* TO 'root'@'localhost';
FLUSH PRIVILEGES;
EOF
        if [ $? -ne 0 ]; then
            echo "Error configurando la replicación, creando la base de datos o asignando permisos"
            pause_continue
        fi

        # Definir nombre del respaldo
        FECHA_RESPALDO=$(date -I)
        NOMBRE_RESPALDO="${DB_REPLICA}-${FECHA_RESPALDO}.sql.gz"

        # Generar respaldo comprimido desde el servidor maestro
        echo "Generando respaldo comprimido desde el servidor maestro..."
        mysqldump -h "$MASTER_HOST" -u"$REPL_USER" -p"$REPL_PASS" $DB_REPLICA | gzip -c --best > /tmp/$NOMBRE_RESPALDO
        if [ $? -ne 0 ]; then
            echo "Error generando el respaldo desde el maestro"
            pause_continue
        fi

        # Restaurar el respaldo en la base de datos local
        echo "Cargando respaldo en la base de datos local..."
        gzip -c -d /tmp/$NOMBRE_RESPALDO | mysql -uroot "${MYSQL_ROOT_AUTH[@]}" $DB_REPLICA
        if [ $? -ne 0 ]; then
            echo "Error restaurando el respaldo en la base de datos local"
            pause_continue
        fi

        # Iniciar el esclavo y mostrar el estado en la misma sesión
        echo "Iniciando el esclavo y mostrando el estado de la replicación..."
        mysql -uroot "${MYSQL_ROOT_AUTH[@]}" <<EOF
START SLAVE;
SHOW SLAVE STATUS\G
EOF
        if [ $? -ne 0 ]; then
            echo "Error ejecutando START SLAVE o mostrando el estado de la replicación"
            pause_continue
        fi

        # Borrar el respaldo temporal
        echo "Eliminando respaldo temporal..."
        rm -f /tmp/$NOMBRE_RESPALDO
        if [ $? -ne 0 ]; then
            echo "Error eliminando el respaldo temporal"
            pause_continue
        fi

        echo "Replicación esclavo configurada correctamente. Puede verificar el estado con: SHOW SLAVE STATUS\\G"
    else
        log_message "Se omitió la configuración de replicación MySQL"
    fi
    save_state "12"
fi

# Paso 13: Configurar base de datos
if [ "$LAST_STATE" -lt "13" ]; then
    log_message "Paso 13: Configurando base de datos"
    gum style --bold "Datos de la base de datos"
    DB_HOST=$(ask_input "Host o IP")
    DB_NAME=$(ask_input "Nombre de la base de datos")
    DB_USER=$(ask_input "Usuario")
    DB_PASSWORD=$(ask_password "Contrasena BD")
    DB_PASSWORD_CONFIRM=$(ask_password "Confirmar contrasena BD")

    if [ "$DB_PASSWORD" = "$DB_PASSWORD_CONFIRM" ]; then
        cat > /var/www/html/deviceqpassv1/protected/config/database.php <<EOF
<?php
return array(
    'connectionString' => 'mysql:host=${DB_HOST};dbname=${DB_NAME}',
    'emulatePrepare' => true,
    'username' => '${DB_USER}',
    'password' => '${DB_PASSWORD}',
    'charset' => 'utf8',
);
EOF
        save_state "13"
    else
        log_error "Las contraseñas no coinciden"
        exit 1
    fi

    # Ejecutar migraciones Yii con hasta 3 intentos
    echo "Ejecutando migraciones Yii..."
    cd /var/www/html/deviceqpassv1
    INTENTOS=0
    EXITO=0
    while [ $INTENTOS -lt 3 ]; do
        echo "Intento $((INTENTOS+1)) de migración..."
        yes | php protected/yiic migrate
        if [ $? -eq 0 ]; then
            echo "Migraciones ejecutadas correctamente."
            EXITO=1
            break
        else
            echo "Error en la migración. Reintentando..."
            ((INTENTOS++))
            sleep 2
        fi
    done
    if [ $EXITO -ne 1 ]; then
        echo "Las migraciones fallaron después de 3 intentos."
        pause_continue
    fi
fi

# Paso 14: Configurar runtime
if [ "$LAST_STATE" -lt "14" ]; then
    log_message "Paso 14: Configurando runtime"
    mkdir -p /var/www/html/deviceqpassv1/protected/runtime
    chmod 777 /var/www/html/deviceqpassv1/protected/runtime
    save_state "14"
fi

# Paso 15: Configurar reglas USB
if [ "$LAST_STATE" -lt "15" ]; then
    log_message "Paso 15: Configurando reglas USB"

    # Obtener versión del sistema
    VERSION=$(lsb_release -r | awk '{print $2}')

    # Crear archivo de reglas USB
    if (( $(echo "$VERSION < 9" | bc -l) )); then
        cat > /etc/udev/rules.d/99-usb-serial.rules <<EOF
SUBSYSTEM=="tty", KERNELS=="1-1.2", SYMLINK+="usbsupizq"
SUBSYSTEM=="tty", KERNELS=="1-1.4", SYMLINK+="usbsupder"
SUBSYSTEM=="tty", KERNELS=="1-1.3", SYMLINK+="usbinfizq"
SUBSYSTEM=="tty", KERNELS=="1-1.5", SYMLINK+="usbinfder"
EOF
    else
        cat > /etc/udev/rules.d/99-usb-serial.rules <<EOF
SUBSYSTEM=="tty", KERNELS=="1-1.3", SYMLINK+="usbsupder"
SUBSYSTEM=="tty", KERNELS=="1-1.2", SYMLINK+="usbinfder"
SUBSYSTEM=="tty", KERNELS=="1-1.1.3", SYMLINK+="usbinfizq"
SUBSYSTEM=="tty", KERNELS=="1-1.1.2", SYMLINK+="usbsupizq"
EOF
    fi

    save_state "15"
fi

# Paso 16: Configurar IP estática
if [ "$LAST_STATE" -lt "16" ]; then
    log_message "Paso 16: Configuración de IP estática"
    if ask_confirm "Desea configurar la IP estatica?"; then
        IP_STATIC=$(ask_input "IP estatica deseada")

        # Extraer los primeros tres octetos de la IP
        IP_BASE=$(echo $IP_STATIC | cut -d. -f1-3)

        cat >> /etc/dhcpcd.conf <<EOF

interface eth0
static ip_address=$IP_STATIC
static routers=$IP_BASE.1
static netmask=255.255.255.0
static domain_name_servers=8.8.8.8
EOF

        save_state "16"
    else
        log_message "Se omitió la configuración de IP estática"
        save_state "16"
    fi
fi

# Paso 17: Configurar cron
if [ "$LAST_STATE" -lt "17" ]; then
    log_message "Paso 17: Configurando cron"

    # Backup del crontab
    cp /etc/crontab /etc/crontab.backup
    if [ $? -ne 0 ]; then
        echo "Error haciendo backup del crontab"
        pause_continue
    fi

    # Paso a paso para cada cron
    if ask_confirm "Configurar cron para reiniciar_lectores.sh?"; then
        echo "* * * * * root sh /root/reiniciar_lectores.sh" >> /etc/crontab
        if [ $? -ne 0 ]; then
            echo "Error agregando cron para reiniciar_lectores.sh"
            pause_continue
        fi

        # Preguntar cuántos lectores se van a configurar
        NUM_LECTORES=$(gum choose --header "Cuantos lectores?" "1" "2")

        if [ "$NUM_LECTORES" = "2" ]; then
            # Selección para el lector izquierdo
            seleccionar_puerto_usb "lector izquierdo" PUERTO_IZQ

            # Selección para el lector derecho
            seleccionar_puerto_usb "lector derecho" PUERTO_DER

            cat > /root/tags.py <<EOF
from RPi import GPIO
import subprocess
import serial
import time
import datetime
import json
import codecs
import smbus
import binascii

I2C_ADDR  = 0x27
LCD_WIDTH = 16

LCD_CHR = 1
LCD_CMD = 0

LCD_LINE_1 = 0x80
LCD_LINE_2 = 0xC0
LCD_LINE_3 = 0x94
LCD_LINE_4 = 0xD4

LCD_BACKLIGHT  = 0x08

ENABLE = 0b00000100

E_PULSE = 0.0005
E_DELAY = 0.0005

ser = serial.Serial('/dev/$PUERTO_IZQ', 9600, timeout=0)
ser.flushInput()
ser.flushOutput()
ser2 = serial.Serial('/dev/$PUERTO_DER', 9600, timeout=0)
ser2.flushInput()
ser2.flushOutput()

while True :
    data_raw = ser.readline()
    data_raw=binascii.hexlify(data_raw)
    qr_code = data_raw
    if(data_raw):
        print(data_raw)
        try:
            output_file = open("Output.txt", "a+")
        except:
            output_file = open("Output.txt", "w")
        ts= time.time()
        st = datetime.datetime.fromtimestamp(ts).strftime('%Y-%m-%d %H:%M:%S')
        data_raw= "[" + st + "]" + "  " + data_raw+'\n'
        output_file.write(data_raw)
        output_file.flush()

        qr_code = "/var/www/html/qpasslitesis/protected/./yiic interaccion interaccion --tipo=salida --qrcode=" + qr_code
        term_out = subprocess.check_output(qr_code,shell=True)
        str_term_out = term_out.decode('utf-8')
        term_out=json.loads(str_term_out)
        msg= term_out["message"]
        n = len(msg)
        status = term_out["status"]
        if (status==1):
            if (n<16):
                GPIO.output(21, True)
            else:
                GPIO.output(21, True)
            time.sleep(3)
            GPIO.output(21,False)
        else:
            if (n<16):
                GPIO.output(20, True)
            else:
                GPIO.output(20, True)
            time.sleep(3)
            GPIO.output(20,False)
        time.sleep(1)
        output_file.close()
EOF
            if [ $? -ne 0 ]; then
                echo "Error creando tags.py para dos lectores"
                pause_continue
            fi
        else
            # Selección para un solo lector
            seleccionar_puerto_usb "lector" PUERTO_UNICO

            cat > /root/tags.py <<EOF
from RPi import GPIO
import subprocess
import serial
import time
import datetime
import json
import codecs
import smbus
import binascii

I2C_ADDR  = 0x27
LCD_WIDTH = 16

LCD_CHR = 1
LCD_CMD = 0

LCD_LINE_1 = 0x80
LCD_LINE_2 = 0xC0
LCD_LINE_3 = 0x94
LCD_LINE_4 = 0xD4

LCD_BACKLIGHT  = 0x08

ENABLE = 0b00000100

E_PULSE = 0.0005
E_DELAY = 0.0005

ser = serial.Serial('/dev/$PUERTO_UNICO', 9600, timeout=0)
ser.flushInput()
ser.flushOutput()

while True :
    data_raw = ser.readline()
    data_raw=binascii.hexlify(data_raw)
    qr_code = data_raw
    if(data_raw):
        print(data_raw)
        try:
            output_file = open("Output.txt", "a+")
        except:
            output_file = open("Output.txt", "w")
        ts= time.time()
        st = datetime.datetime.fromtimestamp(ts).strftime('%Y-%m-%d %H:%M:%S')
        data_raw= "[" + st + "]" + "  " + data_raw+'\n'
        output_file.write(data_raw)
        output_file.flush()

        qr_code = "/var/www/html/qpasslitesis/protected/./yiic interaccion interaccion --tipo=salida --qrcode=" + qr_code
        term_out = subprocess.check_output(qr_code,shell=True)
        str_term_out = term_out.decode('utf-8')
        term_out=json.loads(str_term_out)
        msg= term_out["message"]
        n = len(msg)
        status = term_out["status"]
        if (status==1):
            if (n<16):
                GPIO.output(21, True)
            else:
                GPIO.output(21, True)
            time.sleep(3)
            GPIO.output(21,False)
        else:
            if (n<16):
                GPIO.output(20, True)
            else:
                GPIO.output(20, True)
            time.sleep(3)
            GPIO.output(20,False)
        time.sleep(1)
        output_file.close()
EOF
            if [ $? -ne 0 ]; then
                echo "Error creando tags.py para un lector"
                pause_continue
            fi
        fi

        chmod +x /root/tags.py
        if [ $? -ne 0 ]; then
            echo "Error haciendo ejecutable tags.py"
            pause_continue
        fi
        log_message "Cron y archivos para reiniciar_lectores.sh y tags.py configurados"
    fi

    if ask_confirm "Configurar cron para reiniciar_procesosyii.sh?"; then
        echo "*/3 * * * * root sh /root/reiniciar_procesosyii.sh" >> /etc/crontab
        if [ $? -ne 0 ]; then
            echo "Error agregando cron para reiniciar_procesosyii.sh"
            pause_continue
        fi

        echo "@reboot root sh /root/reiniciar_procesosyii.sh" >> /etc/crontab
        if [ $? -ne 0 ]; then
            echo "Error agregando cron @reboot para reiniciar_procesosyii.sh"
            pause_continue
        fi

        # Crear archivo reiniciar_procesosyii.sh
        cat > /root/reiniciar_procesosyii.sh <<'EOF'
#!/bin/bash
gpio export 17 in
echo both > /sys/class/gpio/gpio17/edge
gpio export 18 in
echo both > /sys/class/gpio/gpio18/edge
gpio export 22 in
echo both > /sys/class/gpio/gpio22/edge
gpio export 23 in
echo both > /sys/class/gpio/gpio23/edge
gpio export 25 in
echo both > /sys/class/gpio/gpio25/edge
gpio export 9 in
echo both > /sys/class/gpio/gpio9/edge
EOF
        chmod +x /root/reiniciar_procesosyii.sh
        if [ $? -ne 0 ]; then
            echo "Error creando reiniciar_procesosyii.sh"
            pause_continue
        fi
        log_message "Cron y archivo para reiniciar_procesosyii.sh configurados"
    fi

    if ask_confirm "Configurar cron para reiniciar_slave.sql?"; then
        MYSQL_ROOT_PASS=$(ask_password "Contrasena root MySQL")
        MYSQL_ROOT_PASS_CONFIRM=$(ask_password "Confirmar contrasena MySQL")

        if [ "$MYSQL_ROOT_PASS" = "$MYSQL_ROOT_PASS_CONFIRM" ]; then
            echo "*/2 * * * * root mysql -uroot -p$MYSQL_ROOT_PASS < /root/reiniciar_slave.sql" >> /etc/crontab
            if [ $? -ne 0 ]; then
                echo "Error agregando cron para reiniciar_slave.sql"
                pause_continue
            fi

            # Crear archivo reiniciar_slave.sql
            cat > /root/reiniciar_slave.sql <<'EOF'
stop slave;
start slave;
EOF
            if [ $? -ne 0 ]; then
                echo "Error creando reiniciar_slave.sql"
                pause_continue
            fi
            log_message "Cron para reiniciar_slave.sql configurado"
        else
            log_error "Las contraseñas no coinciden"
            pause_continue
        fi
    fi

    if ask_confirm "Configurar cron para slaveRunning1?"; then
        echo "* * * * * root php /var/www/html/deviceqpassv1/protected/./yiic slaveRunning1" >> /etc/crontab
        if [ $? -ne 0 ]; then
            echo "Error agregando cron para slaveRunning1"
            pause_continue
        fi
        log_message "Cron para slaveRunning1 configurado"
    fi

    # Reiniciar servicio cron
    service cron restart
    if [ $? -ne 0 ]; then
        echo "Error reiniciando el servicio cron"
        pause_continue
    fi

    save_state "17"
fi

# Paso 18: Verificar e instalar Node.js y PM2
if [ "$LAST_STATE" -lt "18" ]; then
    log_message "Paso 18: Verificando Node.js y PM2"

    # Verificar Node.js
    NODE_VERSION=$(node -v 2>/dev/null)
    NODEJS_INSTALLED=false
    NEED_REBOOT=false

    if [ $? -eq 0 ]; then
        echo "Node.js ya está instalado: versión $NODE_VERSION"

        if [[ ! "$NODE_VERSION" =~ ^v6\.14\. ]]; then
            echo "La versión actual de Node.js no es 6.14. Se procederá a reinstalar..."
            INSTALL_NODE=true
            NEED_REBOOT=true
        else
            INSTALL_NODE=false
            NODEJS_INSTALLED=true
        fi
    else
        echo "Node.js no está instalado. Procediendo con la instalación..."
        INSTALL_NODE=true
        NEED_REBOOT=true
    fi

    # Instalar Node.js si es necesario
    if [ "$INSTALL_NODE" = true ]; then
        echo "Instalando Node.js versión 6.14..."

        # Instalar n para manejar la versión específica
        sudo apt-get install npm -y &&
        sudo npm cache clean -f &&
        sudo npm install -g n &&
        sudo n 6.14

        # Verificar instalación
        NODE_VERSION=$(node -v 2>/dev/null)
        if [ $? -eq 0 ]; then
            echo "Node.js instalado correctamente: versión $NODE_VERSION"
            NODEJS_INSTALLED=true
        else
            echo "Error en la instalación de Node.js"
            exit 1
        fi
    fi

    # Intentar instalar PM2
    if [ "$NODEJS_INSTALLED" = true ]; then
        echo "Intentando instalar PM2..."
        if ! npm install -g pm2@3.5.1; then
            echo "Error instalando PM2. Se requiere reiniciar para intentar nuevamente."
            save_state "19"
            reboot
        else
            echo "PM2 instalado correctamente."
        fi
    fi

    save_state "18"
fi

# Paso 19: Configurar proyectos
if [ "$LAST_STATE" -lt "19" ]; then
    log_message "Paso 19: Configurando proyectos"

    CONTINUAR=true
    while [ "$CONTINUAR" = true ]; do
        gum style --border rounded --padding "0 1" --border-foreground 212 "Menu de proyectos"
        TIPO_PROYECTO=$(gum choose --header "Tipo de proyecto" \
            "1. Lectura de QR entrada/salida" \
            "2. Lectura Antena entrada/salida" \
            "3. Antena con sensor" \
            "4. Terminar configuracion")
        TIPO_PROYECTO="${TIPO_PROYECTO%%.*}"

        case $TIPO_PROYECTO in
            1)
                TIPO_QR=$(gum choose --header "Entrada o salida?" "e" "s")

                # Preguntar por paramsFoto
                if ask_confirm "Configurar paramsFoto? (ej: fotoEntrada1)"; then
                    CONFIG_PARAMS_FOTO="s"
                    PARAMS_FOTO=$(ask_input "paramsFoto")
                else
                    CONFIG_PARAMS_FOTO="n"
                fi

                # Preguntar por gruposValidos
                if ask_confirm "Configurar gruposValidos? (ej: 1,2,3)"; then
                    CONFIG_GRUPOS_VALIDOS="s"
                    GRUPOS_VALIDOS=$(ask_input "gruposValidos")
                else
                    CONFIG_GRUPOS_VALIDOS="n"
                fi

                # Preguntar por notificaDisplay (booleano: confirmar ya implica true)
                if ask_confirm "Configurar notificaDisplay?"; then
                    CONFIG_NOTIFICA_DISPLAY="s"
                    NOTIFICA_DISPLAY="true"
                else
                    CONFIG_NOTIFICA_DISPLAY="n"
                fi

                # Preguntar por notificaDisplaySecundario (booleano: confirmar ya implica true)
                if ask_confirm "Configurar notificaDisplaySecundario?"; then
                    CONFIG_NOTIFICA_DISPLAY_SECUNDARIO="s"
                    NOTIFICA_DISPLAY_SECUNDARIO="true"
                else
                    CONFIG_NOTIFICA_DISPLAY_SECUNDARIO="n"
                fi

                # Preguntar por tipo_acceso
                if ask_confirm "Configurar tipo_acceso? (ej: peatonal)"; then
                    CONFIG_TIPO_ACCESO="s"
                    TIPO_ACCESO=$(ask_input "tipo_acceso")
                else
                    CONFIG_TIPO_ACCESO="n"
                fi

                # Preguntar directamente los valores obligatorios
                PUERTA=$(ask_input "Numero de puerta (ej: 1)")
                NOMBRE_ACCESO=$(ask_input "Nombre del acceso (ej: Principal)")
                COUNTER_ACCESO=$(ask_input "counterAcceso (ej: 1)")
                TIPO_PULSO=$(ask_input "tipoPulso (ej: 0)")

                # Configuración de /boot/config.txt y main.php según tipoPulso
                if [ "$TIPO_PULSO" = "0" ]; then
                    echo "gpio=20=op,dh" >> /boot/config.txt
                    echo "gpio=21=op,dh" >> /boot/config.txt
                    # Agregar tipo_pulso_azul en params de main.php si no existe
                    if ! grep -q "'tipo_pulso_azul'" /var/www/html/deviceqpassv1/protected/config/main.php; then
                        sed -i "/'params' *=> *array *( */a\        'tipo_pulso_azul' => true," /var/www/html/deviceqpassv1/protected/config/main.php
                    fi
                else
                    echo "gpio=20=op,dl" >> /boot/config.txt
                    echo "gpio=21=op,dl" >> /boot/config.txt
                fi

                # Asignar valores fijos
                TIEMPO_GRACIA="+120 minutes"
                DINAMICO="true"

                # Seleccionar puerto USB
                seleccionar_puerto_usb "Lector QR" LECTOR_QR

                # Preguntar por gpioPulso
                GPIO_PULSO=$(ask_input "Ingrese el número del gpioPulso: ")

                # Construir los parámetros dinámicamente
                PARAMS="--lectorQR=$LECTOR_QR --gpioPulso=$GPIO_PULSO --counterAcceso=$COUNTER_ACCESO --puerta=$PUERTA --nombreAcceso=\"$NOMBRE_ACCESO\" --tipoPulso=$TIPO_PULSO"

                if [ "$CONFIG_PARAMS_FOTO" = "s" ]; then
                    PARAMS="$PARAMS --paramsFoto=\"$PARAMS_FOTO\""
                fi
                if [ "$CONFIG_GRUPOS_VALIDOS" = "s" ]; then
                    PARAMS="$PARAMS --gruposValidos=\"$GRUPOS_VALIDOS\""
                fi
                if [ "$CONFIG_NOTIFICA_DISPLAY" = "s" ]; then
                    PARAMS="$PARAMS --notificaDisplay=$NOTIFICA_DISPLAY"
                fi
                if [ "$CONFIG_NOTIFICA_DISPLAY_SECUNDARIO" = "s" ]; then
                    PARAMS="$PARAMS --notificaDisplaySecundario=$NOTIFICA_DISPLAY_SECUNDARIO"
                fi
                if [ "$CONFIG_TIPO_ACCESO" = "s" ]; then
                    PARAMS="$PARAMS --tipo_acceso=\"$TIPO_ACCESO\""
                fi

                if [ "$TIPO_QR" = "e" ]; then
                    PARAMS="$PARAMS --tiempo_gracia_entrada=\"$TIEMPO_GRACIA\" --dinamico_entrada=$DINAMICO"
                    pm2 start --name "leerQrEntrada" --interpreter=php /var/www/html/deviceqpassv1/protected/./yiic -- leerqr entrada $PARAMS
                else
                    PARAMS="$PARAMS --tiempo_gracia_salida=\"$TIEMPO_GRACIA\" --dinamico_salida=$DINAMICO"
                    pm2 start --name "leerQrSalida" --interpreter=php /var/www/html/deviceqpassv1/protected/./yiic -- leerqr salida $PARAMS
                fi

                if ask_confirm "Lleva pantalla?"; then
                    # Clonar proyecto del tótem
                    if ! clone_bitbucket_repo "netmxteam/nodescreen.git" /home/pi/totem; then
                        log_error "Fallo al clonar nodescreen (totem). Revise el API token. Se omite la configuracion de pantalla."
                    else

                    # Configurar autostart
                    cat > /etc/xdg/lxsession/LXDE-pi/autostart <<EOF
@lxpanel --profile LXDE-pi
@pcmanfm --desktop --profile LXDE-pi
@xscreensaver -no-splash
@point-rpi
@xset s off
@xset -dpms
@xset s noblank
@unclutter -idle 0
@sed -i 's/"exited_cleanly": false/"exited_cleanly": true/' ~/.config/chromium-browser Default/Preferences
@chromium-browser --kiosk http://localhost:10000 --incognito --noerrdialogs --disable-translate --no-first-run --fast --fast-start --disable-infobars
EOF

                    # Instalar dependencias
                    apt-get install -y xdotool unclutter sed

                    # Configurar display
                    cat >> /boot/config.txt <<EOF
display_rotate=3
avoid_warnings=1
gpio=20=op,dh
gpio=21=op,dh
EOF

                    # Crear script kiosk
                    cat > /home/pi/kiosk.sh <<'EOF'
#!/bin/bash
xset s noblank
xset s off
xset -dpms
unclutter -idle 0.5 -root &
#Descomentar esta linea si es raspberry 4 para rotar la pantalla
#xrandr --output HDMI-1 --mode 1280x720 --rotate right
sed -i 's/"exited_cleanly":false/"exited_cleanly":true/' /home/pi/.config/chromium/Default/Preferences
sed -i 's/"exit_type":"Crashed"/"exit_type":"Normal"/' /home/pi/.config/chromium/Default/Preferences
/usr/bin/chromium-browser --noerrdialogs --disable-infobars --kiosk --incognito --noerrdialogs --disable-translate --no-first-run --fast --fast-start --disable-infobars http://localhost:10000 &
while true; do
    xdotool keydown ctrl+Tab; xdotool keyup ctrl+Tab;
    sleep 10
done
EOF
                    chmod +x /home/pi/kiosk.sh

                    # Crear servicio kiosk
                    cat > /lib/systemd/system/kiosk.service <<EOF
[Unit]
Description=Chromium Kiosk
Wants=graphical.target
After=graphical.target

[Service]
Environment=DISPLAY=:0.0
Environment=XAUTHORITY=/home/pi/.Xauthority
Type=simple
ExecStart=/bin/bash /home/pi/kiosk.sh
Restart=on-abort
User=pi
Group=pi

[Install]
WantedBy=graphical.target
EOF

                    # Habilitar servicio
                    systemctl enable kiosk.service --now

                    # Iniciar proceso PM2 (startup/save se hacen al final del paso 19)
                    pm2 start /home/pi/totem/api.js

                    # Girar pantalla
                    echo "lcd_rotate=2" >> /boot/config.txt
                    fi
                fi
                ;;

            2)
                TIPO_ANTENA=$(gum choose --header "Conexion de antena" "gpio" "usb")

                if [ "$TIPO_ANTENA" = "gpio" ]; then
                    # Configuración antena GPIO
                    if [ ! -d "/home/pi/lectura_carril" ] && ! clone_bitbucket_repo "netmxteam/lecturascarrilwtc.git" /home/pi/lectura_carril; then
                        log_error "Fallo al clonar lecturascarrilwtc. Revise el API token. Se omite la configuracion de antena GPIO."
                    else
                    cp -avRf /home/pi/lectura_carril/params-default.json /home/pi/lectura_carril/params.json

                    TIPO_ANTENA_ES=$(gum choose --header "Entrada o salida?" "e" "s")

                    PARAMS_PATH="/home/pi/lectura_carril/params.json"
                    if [ -f "$PARAMS_PATH" ]; then
                        cp "$PARAMS_PATH" "${PARAMS_PATH}.backup"
                    fi

                    # Leer el JSON actual
                    PARAMS_JSON=$(cat "$PARAMS_PATH")

                    # Reemplazar "IP" por "localhost" en todas las URLs
                    PARAMS_JSON=$(echo "$PARAMS_JSON" | sed 's/http:\/\/IP/http:\/\/localhost/g')
                    echo "$PARAMS_JSON" > "$PARAMS_PATH"

                    if [ "$TIPO_ANTENA_ES" = "e" ]; then
                        NUM_PUERTA_ENTRADA=$(gum choose --header "Puerta de entrada" "1" "2")
                        DATA_ENTRADA_0=$(ask_input "dataEntrada${NUM_PUERTA_ENTRADA}_0 (ej: 17)")
                        DATA_ENTRADA_1=$(ask_input "dataEntrada${NUM_PUERTA_ENTRADA}_1 (ej: 18)")
                        PUERTA_ENTRADA=$(ask_input "puerta${NUM_PUERTA_ENTRADA} (ej: 20)")
                        SENSOR_ENTRADA=$(ask_input "sensor${NUM_PUERTA_ENTRADA} (ej: 26)")

                        # Actualizar los campos en el JSON usando Python
                        python3 - <<END
import json
with open("$PARAMS_PATH") as f:
    data = json.load(f)
n = "$NUM_PUERTA_ENTRADA"
data[0]["dataEntrada" + n + "_0"] = "$DATA_ENTRADA_0"
data[0]["dataEntrada" + n + "_1"] = "$DATA_ENTRADA_1"
data[0]["puerta" + n] = "$PUERTA_ENTRADA"
data[0]["sensor" + n] = "$SENSOR_ENTRADA"
with open("$PARAMS_PATH", "w") as f:
    json.dump(data, f, indent=2)
END

                        pm2 start /home/pi/lectura_carril/lecturaEntradaTag1.js --watch

                    else
                        NUM_PUERTA_SALIDA=$(gum choose --header "Puerta de salida" "1" "2")
                        DATA_SALIDA_0=$(ask_input "data0Salida${NUM_PUERTA_SALIDA} (ej: 22)")
                        DATA_SALIDA_1=$(ask_input "data1Salida${NUM_PUERTA_SALIDA} (ej: 23)")
                        PUERTA_SALIDA=$(ask_input "puertaSalida${NUM_PUERTA_SALIDA} (ej: 21)")

                        # Actualizar los campos en el JSON usando Python
                        python3 - <<END
import json
with open("$PARAMS_PATH") as f:
    data = json.load(f)
n = "$NUM_PUERTA_SALIDA"
data[0]["data0Salida" + n] = "$DATA_SALIDA_0"
data[0]["data1Salida" + n] = "$DATA_SALIDA_1"
data[0]["puertaSalida" + n] = "$PUERTA_SALIDA"
with open("$PARAMS_PATH", "w") as f:
    json.dump(data, f, indent=2)
END

                        pm2 start /home/pi/lectura_carril/lecturaSalidaTag1.js --watch
                    fi

                    echo "Antena GPIO configurada y params.json actualizado."
                    fi
                else
                    # Configuración antena USB
                    echo "Configurando antena USB..."
                    if ! seleccionar_puerto_usb "Antena USB" LECTOR_USB; then
                        echo "No se pudo configurar el puerto USB para la antena"
                        continue
                    fi

                    PUERTA=$(ask_input "Ingrese el número de puerta: ")
                    CARRIL=$(ask_input "Ingrese el número de carril: ")
                    COUNTER_ACCESO=$(ask_input "Ingrese el valor de counterAcceso: ")
                    NOMBRE_ACCESO=$(ask_input "Ingrese el nombre del acceso: ")
                    SEMAFORO_ROJO=$(ask_input "Ingrese el GPIO para semáforo rojo: ")
                    SEMAFORO_VERDE=$(ask_input "Ingrese el GPIO para semáforo verde: ")
                    SEMAFORO_AZUL=$(ask_input "Ingrese el GPIO para semáforo azul: ")
                    TIPO_PULSO=$(ask_input "Ingrese el valor de tipoPulso: ")
                    TIPO_SEMAFORO=$(ask_input "Ingrese el valor de tipoSemaforo: ")

                    # Solo preguntar por gruposValidos si se desea configurar
                    if ask_confirm "Configurar gruposValidos? (ej: 1,2,3)"; then
                        CONFIG_GRUPOS_VALIDOS="s"
                        GRUPOS_VALIDOS=$(ask_input "gruposValidos")
                    else
                        CONFIG_GRUPOS_VALIDOS="n"
                    fi

                    # Solo preguntar por tipo_acceso si se desea configurar
                    if ask_confirm "Configurar tipo_acceso? (ej: vehicular)"; then
                        CONFIG_TIPO_ACCESO="s"
                        TIPO_ACCESO=$(ask_input "tipo_acceso")
                    else
                        CONFIG_TIPO_ACCESO="n"
                    fi

                    # Construir los parámetros dinámicamente
                    PARAMS="--lector=$LECTOR_USB --puerta=$PUERTA --carril=$CARRIL --counterAcceso=$COUNTER_ACCESO --nombreAcceso=\"$NOMBRE_ACCESO\" --semaforoRojo=$SEMAFORO_ROJO --semaforoVerde=$SEMAFORO_VERDE --semaforoAzul=$SEMAFORO_AZUL --tipoPulso=$TIPO_PULSO --tipoSemaforo=$TIPO_SEMAFORO"

                    if [ "$CONFIG_GRUPOS_VALIDOS" = "s" ]; then
                        PARAMS="$PARAMS --gruposValidos=\"$GRUPOS_VALIDOS\""
                    fi
                    if [ "$CONFIG_TIPO_ACCESO" = "s" ]; then
                        PARAMS="$PARAMS --tipo_acceso=\"$TIPO_ACCESO\""
                    fi

                    # Preguntar si es entrada o salida
                    TIPO_USB_ES=$(gum choose --header "Entrada o salida?" "e" "s")

                    if [ "$TIPO_USB_ES" = "e" ]; then
                        pm2 start --name leerTagEntrada --interpreter=php /var/www/html/deviceqpassv1/protected/./yiic -- leertag entrada $PARAMS
                    else
                        pm2 start --name leerTagSalida --interpreter=php /var/www/html/deviceqpassv1/protected/./yiic -- leertag salida $PARAMS
                    fi
                fi
                ;;

            3)
                gum style --bold "Antena con sensor"
                SENSOR_ES=$(gum choose --header "Entrada o salida?" "e" "s")
                if [ "$SENSOR_ES" = "e" ]; then
                    NOMBRE_PM2="leerTagEntrada"
                else
                    NOMBRE_PM2="leerTagSalida"
                fi
                DATA0=$(ask_input "data0 (ej: 17)")
                DATA1=$(ask_input "data1 (ej: 18)")
                NUM_PUERTA=$(ask_input "numPuerta (ej: 2)")
                PUERTA=$(ask_input "puerta (ej: 21)")
                TIPO_ACCESO=$(ask_input "tipoAcceso (ej: 12)")
                SEGUNDOS=$(ask_input "segundos (ej: 2)")
                SENSOR=$(ask_input "sensor (ej: 4)")
                DELAY=$(ask_input "delay (ej: 2)")

                # Lanzar el proceso con pm2
                pm2 start --name "$NOMBRE_PM2" /home/pi/lectura_carril/lecturaSensorAntena.js -- --d0=${DATA0} --d1=${DATA1} --numPuerta=${NUM_PUERTA} --puerta=${PUERTA} --tipoAcceso=${TIPO_ACCESO} --segundos=${SEGUNDOS} --sensor=${SENSOR} --delay=${DELAY}

                # Configurar params.json
                PARAMS_PATH="/home/pi/lectura_carril/params.json"
                if [ -f "$PARAMS_PATH" ]; then
                    cp "$PARAMS_PATH" "${PARAMS_PATH}.backup"
                fi

                # Leer el JSON actual
                PARAMS_JSON=$(cat "$PARAMS_PATH")

                # Reemplazar "IP" por "localhost" en todas las URLs
                PARAMS_JSON=$(echo "$PARAMS_JSON" | sed 's/http:\/\/IP/http:\/\/localhost/g')
                echo "$PARAMS_JSON" > "$PARAMS_PATH"

                # Actualizar los campos en el JSON usando Python
                python3 - <<END
import json
with open("$PARAMS_PATH") as f:
    data = json.load(f)
data[0]["d0"] = int("$DATA0")
data[0]["d1"] = int("$DATA1")
data[0]["numPuerta"] = int("$NUM_PUERTA")
data[0]["puerta"] = int("$PUERTA")
data[0]["tipoAcceso"] = int("$TIPO_ACCESO")
data[0]["segundos"] = int("$SEGUNDOS")
data[0]["sensor"] = int("$SENSOR")
data[0]["delay"] = int("$DELAY")
with open("$PARAMS_PATH", "w") as f:
    json.dump(data, f, indent=2)
END

                echo "Antena con sensor configurada y params.json actualizado."
                ;;

            4)
                CONTINUAR=false
                ;;

            *)
                echo "Opción no válida"
                ;;
        esac

        if [ "$TIPO_PROYECTO" != "4" ]; then
            if ! ask_confirm "Desea configurar otro proyecto?"; then
                CONTINUAR=false
            fi
        fi
    done

    # Persistir los procesos PM2 iniciados en este paso (QR, antena, sensor, totem)
    # para que sobrevivan a un reinicio del dispositivo.
    pm2 startup
    pm2 save

    save_state "19"
    log_message "Configuración completada exitosamente"
fi

# Paso 20: Mensaje final de cierre
if [ "$LAST_STATE" -lt "20" ]; then
    log_message "Paso 20: Configuracion finalizada. El sistema esta listo para usarse."
    gum style --foreground 212 --bold "Configuracion completada."
    save_state "20"
fi
