#!/usr/bin/env bash
set -euo pipefail

DOMAIN="vscode.revizeautocenter.shop"
PORT="5999"
INSTALL_DIR="/opt/happier-vps"
RELAY_IMAGE="happierdev/relay-server:latest"
DEVBOX_IMAGE="happierdev/dev-box:latest"
CADDY_IMAGE="caddy:2-alpine"
CADDY_IP="172.28.0.2"
RELAY_IP="172.28.0.3"
DEVBOX_IP="172.28.0.4"
SUBNET="172.28.0.0/24"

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

echo "DNS resolvido: $(getent hosts "$DOMAIN" | head -n 1). Confirme que esse é o IP da VPS."
echo "Portas 80, 443 e $PORT precisam estar liberadas no firewall."

mkdir -p "$INSTALL_DIR"
cd "$INSTALL_DIR"
umask 077

if [[ ! -f .env ]] || ! grep -q '^HANDY_MASTER_SECRET=' .env; then
  secret="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  printf 'HANDY_MASTER_SECRET=%s\n' "$secret" >> .env
fi
chmod 600 .env

cat > Caddyfile <<EOF
$DOMAIN {
  reverse_proxy relay:$PORT
}
EOF

cat > docker-compose.yml <<EOF
services:
  relay:
    image: ${RELAY_IMAGE}
    container_name: happier-relay
    restart: unless-stopped
    ports:
      - "${PORT}:${PORT}"
    environment:
      PORT: "${PORT}"
      HAPPIER_PUBLIC_SERVER_URL: "https://${DOMAIN}"
      HAPPIER_WEBAPP_URL: "https://${DOMAIN}"
      HAPPIER_SERVER_TRUST_PROXY: "${CADDY_IP}"
      HAPPIER_SERVER_FLAVOR: light
      HAPPIER_DB_PROVIDER: sqlite
      HAPPIER_FILES_BACKEND: local
      HANDY_MASTER_SECRET: \${HANDY_MASTER_SECRET}
    volumes:
      - relay-data:/data
    networks:
      happier:
        ipv4_address: ${RELAY_IP}

  caddy:
    image: ${CADDY_IMAGE}
    container_name: happier-caddy
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy-data:/data
      - caddy-config:/config
    networks:
      happier:
        ipv4_address: ${CADDY_IP}

  devbox:
    image: ${DEVBOX_IMAGE}
    container_name: happier-devbox
    restart: unless-stopped
    stdin_open: true
    tty: true
    command: ["tail", "-f", "/dev/null"]
    environment:
      HAPPIER_PROVIDER_CLIS: agy
    volumes:
      - devbox-home:/home/happier/.happier
      - devbox-local:/home/happier/.local
      - devbox-gemini:/home/happier/.gemini
      - devbox-workspace:/workspace
    depends_on:
      - relay
    networks:
      happier:
        ipv4_address: ${DEVBOX_IP}

networks:
  happier:
    driver: bridge
    ipam:
      config:
        - subnet: ${SUBNET}

volumes:
  relay-data:
  caddy-data:
  caddy-config:
  devbox-home:
  devbox-local:
  devbox-gemini:
  devbox-workspace:
EOF

docker compose pull
docker compose up -d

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

echo "Aguardando HTTPS em https://$DOMAIN/health"
for _ in $(seq 1 30); do
  if curl -fsS "https://$DOMAIN/health" >/dev/null 2>&1; then
    break
  fi
  sleep 4
done
if ! curl -fsS "https://$DOMAIN/health" >/dev/null 2>&1; then
  echo "HTTPS não respondeu. Confirme portas 80/443 e o certificado do Caddy: docker compose logs caddy" >&2
  exit 1
fi

if ! docker compose exec -T devbox agy --version >/dev/null 2>&1; then
  echo "Antigravity CLI não foi instalado no devbox. Veja: docker compose logs devbox" >&2
  exit 1
fi

echo "Pronto."
echo "Relay: https://$DOMAIN (porta local $PORT)"
echo "No celular, adicione https://$DOMAIN em Relay settings e use a mesma conta."
echo "Para logar no agente depois: docker compose exec -it devbox bash"
echo "Dentro do container: happier setup --relay https://$DOMAIN"
echo "Depois: happier agy auth login"
