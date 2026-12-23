#!/usr/bin/env bash
# Envía un correo con archivos de evidencia adjuntos (MIME) usando el sendmail de postfix.
# No depende de la variante de 'mail' instalada (bsd-mailx, mailutils, s-nail).
#
# Postfix rechaza los correos mayores a message_size_limit (10 MB si no se configura) con
# "message file too big". Los adjuntos van tal cual mientras quepan; si no, cada uno se
# manda comprimido en un .zip con su mismo nombre. El .zip se crea junto a la evidencia,
# en el directorio temporal que el rol elimina después del envío.

set -euo pipefail

if [[ $# -lt 4 ]]; then
    echo "Uso: $0 <FROM> <TO> <SUBJECT> <ARCHIVO1> [ARCHIVO2 ...]" >&2
    exit 1
fi

FROM="$1"
TO="$2"
SUBJECT="$3"
shift 3

for file in "$@"; do
    [[ -f "$file" ]] || {
        echo "ERROR: No existe el archivo de evidencia: $file" >&2
        exit 1
    }
done

SENDMAIL="$(command -v sendmail || true)"
[[ -n "$SENDMAIL" ]] || SENDMAIL="/usr/sbin/sendmail"
[[ -x "$SENDMAIL" ]] || {
    echo "ERROR: No se encuentra sendmail (postfix)." >&2
    exit 1
}

# 0 = sin límite. Si no se puede consultar, se asume el valor por defecto de postfix.
POSTCONF="$(command -v postconf || echo /usr/sbin/postconf)"
SIZE_LIMIT="$("$POSTCONF" -h message_size_limit 2>/dev/null || true)"
[[ "$SIZE_LIMIT" =~ ^[0-9]+$ ]] || SIZE_LIMIT=10240000

python3 - "$FROM" "$TO" "$SUBJECT" "$SIZE_LIMIT" "$@" <<'PY' | "$SENDMAIL" -t -oi -f "$FROM"
import mimetypes
import os
import sys
import zipfile
from email.message import EmailMessage

# Aunque postfix acepte más, los servidores de correo de destino suelen rechazar mensajes
# mayores a 25 MB: a partir de aquí se comprime.
MAX_UNCOMPRESSED = 20_000_000


def mail_size(paths):
    """Tamaño aproximado del correo: base64 agrega ~37 %."""
    return int(sum(os.path.getsize(path) for path in paths) * 1.4) + 10_000


def compress(path):
    if path.lower().endswith(".zip"):
        return path
    target = os.path.splitext(path)[0] + ".zip"
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.write(path, os.path.basename(path))
    return target


sender, to, subject, size_limit, *files = sys.argv[1:]
size_limit = int(size_limit) or float("inf")
body = "Se adjunta evidencia PCI DSS generada por Ansible."

if mail_size(files) > min(size_limit, MAX_UNCOMPRESSED):
    files = [compress(path) for path in files]
    body += "\nPor su tamaño, la evidencia va comprimida en .zip."
    if mail_size(files) > size_limit:
        sys.exit(
            f"ERROR: La evidencia comprimida necesita un correo de {mail_size(files)} bytes y postfix "
            f"acepta {size_limit}: aumentar message_size_limit (y mailbox_size_limit) en postfix."
        )

msg = EmailMessage()
msg["From"] = sender
msg["To"] = to
msg["Subject"] = subject
msg.set_content(body)
for path in files:
    ctype, _ = mimetypes.guess_type(path)
    maintype, subtype = (ctype or "application/octet-stream").split("/", 1)
    with open(path, "rb") as fh:
        msg.add_attachment(fh.read(), maintype=maintype, subtype=subtype,
                           filename=os.path.basename(path))
sys.stdout.buffer.write(bytes(msg))
PY
