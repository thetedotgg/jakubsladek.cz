# Statický web v nginx bez práv roota. Kontext sestavuje deploy/release.sh:
# nginx.conf, security-headers.conf, robots-headers.conf a site/ (výstup npm run build).
FROM nginx:1.29.8-alpine@sha256:5616878291a2eed594aee8db4dade5878cf7edcb475e59193904b198d9b830de
COPY nginx.conf /etc/nginx/nginx.conf
COPY security-headers.conf robots-headers.conf /etc/nginx/
COPY --chown=root:root site/ /usr/share/nginx/html/
RUN find /usr/share/nginx/html -type d -exec chmod 755 {} + \
 && find /usr/share/nginx/html -type f -exec chmod 644 {} + \
 && nginx -t
USER nginx
EXPOSE 8080
CMD ["nginx", "-g", "daemon off;"]
