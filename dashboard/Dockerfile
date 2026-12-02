# Dashboard admin TrendPilot — static site (nginx)
# Dokploy: buat Application → Build type Dockerfile → path dashboard/
# Env: TP_API_BASE=https://n8n.domain-anda.com/webhook/trendpilot
FROM nginx:1.27-alpine
COPY index.html config.js /usr/share/nginx/html/
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY docker-entrypoint.d/40-tp-config.sh /docker-entrypoint.d/40-tp-config.sh
RUN chmod +x /docker-entrypoint.d/40-tp-config.sh
EXPOSE 80
