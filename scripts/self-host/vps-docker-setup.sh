#!/usr/bin/env bash
set -euo pipefail

DOMAIN="myhappie.duckdns.org"
PORT="5999"
INSTALL_DIR="/opt/happier-vps"
RELAY_IMAGE="happierdev/relay-server:latest"
DEVBOX_IMAGE="happierdev/dev-box:latest"
CADDY_IMAGE="caddy:2-alpine"

SKIP_CADDY="${HAPPIER_SKIP_CADDY:-auto}"
RELAY_BIND="${HAPPIER_RELAY_BIND:-}"
PROVIDER_CLIS="${HAPPIER_PROVIDER_CLIS:-agy}"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Execute como root: sudo bash $0" >&2
  exit 1
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "curl é obrigatório." >&2
  exit 1
fi

if ! command -v docker >/dev/null 2>&1; then
  echo "Docker não encontrado. Instalando pelo script oficial do Docker..." >&2
  curl -fsSL https://get.docker.com | sh
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "Docker Compose não encontrado. Instale o plugin compose e rode novamente." >&2
  exit 1
fi

if ! command -v getent >/dev/null 2>&1; then
  echo "getent é obrigatório para validar o DNS." >&2
  exit 1
fi

if ! getent hosts "$DOMAIN" >/dev/null 2>&1; then
  echo "DNS de $DOMAIN ainda não resolve. Crie o registro A apontando para o IP desta VPS e aguarde a propagação." >&2
  exit 1
fi

port_in_use() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -ltnH "( sport = :$port )" 2>/dev/null | grep -q . && return 0
  fi
  if command -v lsof >/dev/null 2>&1; then
    lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1 && return 0
  fi
  return 1
}

USE_CADDY=1
case "$SKIP_CADDY" in
  1|true|yes) USE_CADDY=0 ;;
  0|false|no) USE_CADDY=1 ;;
  auto)
    if port_in_use 443; then
      USE_CADDY=0
      echo "Porta 443 já está em uso; Caddy será ignorado e o nginx/proxy existente deve encaminhar para o relay."
    fi
    ;;
  *)
    echo "Valor inválido para HAPPIER_SKIP_CADDY: $SKIP_CADDY (use auto|1|0)" >&2
    exit 1
    ;;
esac

if [[ -z "$RELAY_BIND" ]]; then
  if [[ "$USE_CADDY" -eq 1 ]]; then
    RELAY_BIND="0.0.0.0"
  else
    RELAY_BIND="127.0.0.1"
  fi
fi

echo "DNS resolvido: $(getent hosts "$DOMAIN" | head -n 1). Confirme que esse é o IP da VPS."
if [[ "$USE_CADDY" -eq 1 ]]; then
  echo "Portas 443 e $PORT precisam estar liberadas no firewall."
else
  echo "Relay será exposto em ${RELAY_BIND}:${PORT}; configure seu proxy HTTPS existente para ${DOMAIN}."
fi

mkdir -p "$INSTALL_DIR"
cd "$INSTALL_DIR"
umask 077

if [[ ! -f .env ]] || ! grep -q '^HANDY_MASTER_SECRET=' .env; then
  secret="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  printf 'HANDY_MASTER_SECRET=%s\n' "$secret" >> .env
fi
chmod 600 .env

if [[ "$USE_CADDY" -eq 1 ]]; then
  cat > Caddyfile <<EOF
{
	auto_https disable_redirects
}

$DOMAIN {
	tls {
		issuer acme {
			disable_http_challenge
		}
	}
	reverse_proxy relay:$PORT
}
EOF
fi

if [[ "$USE_CADDY" -eq 1 ]]; then
  cat > docker-compose.yml <<EOF
services:
  relay:
    image: ${RELAY_IMAGE}
    container_name: happier-relay
    restart: unless-stopped
    ports:
      - "${RELAY_BIND}:${PORT}:${PORT}"
    environment:
      PORT: "${PORT}"
      HAPPIER_PUBLIC_SERVER_URL: "https://${DOMAIN}"
      HAPPIER_WEBAPP_URL: "https://${DOMAIN}"
      HAPPIER_SERVER_TRUST_PROXY: "uniquelocal"
      HAPPIER_SERVER_FLAVOR: light
      HAPPIER_DB_PROVIDER: sqlite
      HAPPIER_FILES_BACKEND: local
      HANDY_MASTER_SECRET: \${HANDY_MASTER_SECRET}
    volumes:
      - relay-data:/data
    networks:
      - happier

  caddy:
    image: ${CADDY_IMAGE}
    container_name: happier-caddy
    restart: unless-stopped
    ports:
      - "443:443"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy-data:/data
      - caddy-config:/config
    networks:
      - happier

  devbox:
    image: ${DEVBOX_IMAGE}
    container_name: happier-devbox
    restart: unless-stopped
    stdin_open: true
    tty: true
    command: ["tail", "-f", "/dev/null"]
    environment:
      HAPPIER_PROVIDER_CLIS: ${PROVIDER_CLIS}
    volumes:
      - devbox-home:/home/happier/.happier
      - devbox-local:/home/happier/.local
      - devbox-gemini:/home/happier/.gemini
      - devbox-workspace:/workspace
    depends_on:
      - relay
    networks:
      - happier

networks:
  happier:
    driver: bridge

volumes:
  relay-data:
  caddy-data:
  caddy-config:
  devbox-home:
  devbox-local:
  devbox-gemini:
  devbox-workspace:
EOF
else
  cat > docker-compose.yml <<EOF
services:
  relay:
    image: ${RELAY_IMAGE}
    container_name: happier-relay
    restart: unless-stopped
    ports:
      - "${RELAY_BIND}:${PORT}:${PORT}"
    environment:
      PORT: "${PORT}"
      HAPPIER_PUBLIC_SERVER_URL: "https://${DOMAIN}"
      HAPPIER_WEBAPP_URL: "https://${DOMAIN}"
      HAPPIER_SERVER_TRUST_PROXY: "uniquelocal"
      HAPPIER_SERVER_FLAVOR: light
      HAPPIER_DB_PROVIDER: sqlite
      HAPPIER_FILES_BACKEND: local
      HANDY_MASTER_SECRET: \${HANDY_MASTER_SECRET}
    volumes:
      - relay-data:/data
    networks:
      - happier

  devbox:
    image: ${DEVBOX_IMAGE}
    container_name: happier-devbox
    restart: unless-stopped
    stdin_open: true
    tty: true
    command: ["tail", "-f", "/dev/null"]
    environment:
      HAPPIER_PROVIDER_CLIS: ${PROVIDER_CLIS}
    volumes:
      - devbox-home:/home/happier/.happier
      - devbox-local:/home/happier/.local
      - devbox-gemini:/home/happier/.gemini
      - devbox-workspace:/workspace
    depends_on:
      - relay
    networks:
      - happier

networks:
  happier:
    driver: bridge

volumes:
  relay-data:
  devbox-home:
  devbox-local:
  devbox-gemini:
  devbox-workspace:
EOF
fi

docker compose pull
docker compose up -d --remove-orphans

echo "Aguardando relay em http://127.0.0.1:$PORT/health"
for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
if ! curl -fsS "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
  echo "Relay não ficou saudável. Veja: docker compose logs relay" >&2
  exit 1
fi

if [[ "$USE_CADDY" -eq 1 ]]; then
  echo "Aguardando HTTPS em https://$DOMAIN/health"
  for _ in $(seq 1 30); do
    if curl -fsS "https://$DOMAIN/health" >/dev/null 2>&1; then
      break
    fi
    sleep 4
  done
  if ! curl -fsS "https://$DOMAIN/health" >/dev/null 2>&1; then
    echo "HTTPS não respondeu. Confirme a porta 443 e o certificado do Caddy: docker compose logs caddy" >&2
    exit 1
  fi
else
  cat > nginx-happier.conf <<EOF
server {
    server_name ${DOMAIN};
    location / {
        proxy_pass http://127.0.0.1:${PORT};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 86400s;
        proxy_send_timeout 86400s;
    }
    listen 80;
}
EOF
  echo
  echo "HTTPS NÃO foi configurado automaticamente (porta 443 já estava em uso)."
  echo "Config nginx pronta em ${INSTALL_DIR}/nginx-happier.conf (proxy -> http://127.0.0.1:${PORT})."
  echo "Para ativar:"
  echo "  sudo cp ${INSTALL_DIR}/nginx-happier.conf /etc/nginx/sites-available/happier.conf"
  echo "  sudo ln -s /etc/nginx/sites-available/happier.conf /etc/nginx/sites-enabled/  # se aplicável"
  echo "  sudo nginx -t && sudo systemctl reload nginx"
  echo "  sudo certbot --nginx -d ${DOMAIN}"
fi

if [[ -n "$PROVIDER_CLIS" ]]; then
  echo "Aguardando instalação dos provider CLIs no devbox (${PROVIDER_CLIS})..."
  provider_ok=0
  for _ in $(seq 1 60); do
    if docker compose exec -T devbox sh -lc 'command -v agy >/dev/null 2>&1 || command -v antigravity >/dev/null 2>&1' >/dev/null 2>&1; then
      provider_ok=1
      break
    fi
    # if the container exited (entrypoint failed), don't keep waiting forever
    status="$(docker inspect -f '{{.State.Status}}' happier-devbox 2>/dev/null || true)"
    if [[ "$status" == "exited" || "$status" == "dead" ]]; then
      break
    fi
    sleep 2
  done
  if [[ "$provider_ok" -ne 1 ]]; then
    echo "Aviso: provider CLI (${PROVIDER_CLIS}) não confirmado no devbox. O relay está OK." >&2
    echo "Veja logs: docker compose -f ${INSTALL_DIR}/docker-compose.yml logs --tail=200 devbox" >&2
    echo "Tente manualmente: docker compose -f ${INSTALL_DIR}/docker-compose.yml exec -it devbox happier install provider ${PROVIDER_CLIS}" >&2
  fi
fi

echo "Pronto."
echo "Relay: https://$DOMAIN (porta local $PORT)"
echo "No celular, adicione https://$DOMAIN em Relay settings e use a mesma conta."
echo "Para logar no agente depois: docker compose exec -it devbox bash"
echo "Dentro do container: happier setup --relay https://$DOMAIN"
echo "Depois: happier agy auth login"
