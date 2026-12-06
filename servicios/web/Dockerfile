# Front web de RetailAndino (subred / namespace "publica").
# Sirve la tienda y hace de API gateway hacia los microservicios de la zona privada.
#   docker build -t retailandino/web:1.0 servicios/web
FROM nginxinc/nginx-unprivileged:1.27-alpine
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY index.html /usr/share/nginx/html/index.html
EXPOSE 8080
