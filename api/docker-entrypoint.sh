#!/usr/bin/env bash
set -euo pipefail

if [[ "${SHEIN_ENABLE_REMOTE_BROWSER:-1}" == "1" || "${SHEIN_ENABLE_REMOTE_BROWSER:-1}" == "true" ]]; then
  vnc_password_file="${SHEIN_VNC_PASSWORD_FILE:-/run/vnc-data/password}"
  mkdir -p "$(dirname "$vnc_password_file")"
  if [[ -s "$vnc_password_file" ]]; then
    vnc_password="$(cat "$vnc_password_file")"
  else
    vnc_password="${SHEIN_VNC_PASSWORD:-}"
    printf '%s' "$vnc_password" > "$vnc_password_file"
    chmod 600 "$vnc_password_file"
  fi
  if [[ ${#vnc_password} -lt 8 || "$vnc_password" =~ (replace|change|your|default) ]]; then
    echo "[ENTRYPOINT] SHEIN_VNC_PASSWORD must be a real password of at least 8 characters when the remote browser is enabled." >&2
    exit 1
  fi

  # Keep the proxy's Basic Auth login on the same password as x11vnc. The
  # saved VNC password is the source of truth, so a password changed in the
  # app (or an older Basic Auth file) can never leave the two logins apart.
  basic_auth_file="${SHEIN_VNC_BASIC_AUTH_FILE:-/run/vnc-auth/.htpasswd}"
  if [[ -d "$basic_auth_file" ]]; then
    echo "[ENTRYPOINT] WARNING: ${basic_auth_file} is a directory, so the noVNC Basic Auth login cannot be kept in sync." >&2
    echo "[ENTRYPOINT] WARNING: On the host run: rm -rf .runtime/shein_vnc_passwd && touch .runtime/shein_vnc_passwd, then recreate this container." >&2
  else
    auth_user="admin"
    auth_hash=""
    if [[ -s "$basic_auth_file" ]]; then
      auth_line="$(head -n 1 "$basic_auth_file")"
      auth_user="${auth_line%%:*}"
      auth_hash="${auth_line#*:}"
      [[ -n "$auth_user" ]] || auth_user="admin"
    fi
    auth_ok=0
    if [[ "$auth_hash" == '$apr1$'* ]]; then
      auth_salt="$(cut -d'$' -f3 <<<"$auth_hash")"
      if [[ "$(printf '%s\n' "$vnc_password" | openssl passwd -apr1 -salt "$auth_salt" -stdin)" == "$auth_hash" ]]; then
        auth_ok=1
      fi
    fi
    if [[ "$auth_ok" -ne 1 ]]; then
      new_hash="$(printf '%s\n' "$vnc_password" | openssl passwd -apr1 -stdin)"
      # Write in place: a single-file bind mount cannot be replaced by rename.
      printf '%s:%s\n' "$auth_user" "$new_hash" > "$basic_auth_file"
      chmod 640 "$basic_auth_file" || true
      chown 0:33 "$basic_auth_file" 2>/dev/null || true
      echo "[ENTRYPOINT] Synced noVNC Basic Auth login (${auth_user}) with the VNC password."
    fi
  fi

  display_number="${DISPLAY:-:99}"
  screen_size="${SHEIN_SCREEN_SIZE:-1280x800x24}"
  disp_id="${display_number#:}"

  echo "[ENTRYPOINT] Starting Xvfb on display ${display_number}..."
  Xvfb "$display_number" -screen 0 "$screen_size" -nolisten tcp >/tmp/xvfb.log 2>&1 &

  # Wait for display socket
  for i in $(seq 1 30); do
    if [[ -e "/tmp/.X11-unix/X${disp_id}" ]]; then
      echo "[ENTRYPOINT] Xvfb display ${display_number} is ready."
      break
    fi
    sleep 0.2
  done

  VNC_AUTH="-nopw"
  if [[ -n "$vnc_password" ]]; then
    mkdir -p /root/.vnc
    x11vnc -storepasswd "$vnc_password" /root/.vnc/passwd
    VNC_AUTH="-rfbauth /root/.vnc/passwd"
  fi

  echo "[ENTRYPOINT] Starting x11vnc..."
  x11vnc -display "$display_number" -localhost -forever -shared -rfbport 5900 ${VNC_AUTH} >/tmp/x11vnc.log 2>&1 &
  sleep 0.5

  echo "[ENTRYPOINT] Starting websockify / noVNC on 0.0.0.0:6080..."
  websockify --web=/usr/share/novnc/ 0.0.0.0:6080 127.0.0.1:5900 >/tmp/websockify.log 2>&1 &
fi

exec "$@"
