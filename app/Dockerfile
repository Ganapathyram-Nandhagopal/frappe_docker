# ERPNext v15 all-in-one application image for Render.
#
# Why one container: Render persistent disks attach to exactly one service,
# and every Frappe process (gunicorn, socket.io, workers, scheduler, nginx)
# needs the same sites/ directory (site_config.json + uploaded files).
# So they share this container and its disk; MariaDB and Redis run as
# separate private services.
#
# Base image is the official frappe_docker production build
# (Frappe v15 + ERPNext v15, Python 3.11, Node 22, Debian bookworm).
ARG ERPNEXT_IMAGE=frappe/erpnext
ARG ERPNEXT_VERSION=v15.127.0
FROM ${ERPNEXT_IMAGE}:${ERPNEXT_VERSION}

USER root

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install --no-install-recommends -y supervisor \
    && rm -rf /var/lib/apt/lists/* \
    # Lightweight health endpoint for Render (answers as soon as nginx is up,
    # so the first deploy is not killed while the site is still being created).
    && sed -i 's#^\(\s*\)root /home/frappe/frappe-bench/sites;#&\n\1location = /healthz { access_log off; default_type text/plain; return 200 "ok\\n"; }#' \
         /templates/nginx/frappe.conf.template \
    && grep -q 'location = /healthz' /templates/nginx/frappe.conf.template \
    # Pass the browser's Origin through to socket.io. Upstream rewrites it to the
    # site name, which only works when the site name equals the public hostname;
    # here every hostname maps to one fixed SITE_NAME, so Frappe's
    # "Host must equal Origin" check would reject every websocket.
    && sed -i 's#proxy_set_header Origin .*;#proxy_set_header Origin $http_origin;#' \
         /templates/nginx/frappe.conf.template \
    && grep -q 'proxy_set_header Origin $http_origin;' /templates/nginx/frappe.conf.template

COPY supervisord.conf /etc/supervisor/supervisord.conf
COPY render-entrypoint.sh /usr/local/bin/render-entrypoint.sh
COPY site-init.sh /usr/local/bin/site-init.sh
RUN chmod 755 /usr/local/bin/render-entrypoint.sh /usr/local/bin/site-init.sh

# nginx is the only public listener; gunicorn (8000) and socket.io (9000)
# are bound to localhost only.
ENV NGINX_LISTEN_PORT=8080 \
    PORT=8080 \
    BACKEND=127.0.0.1:8000 \
    SOCKETIO=127.0.0.1:9000
EXPOSE 8080

WORKDIR /home/frappe/frappe-bench
# Entrypoint starts as root only to fix disk ownership, then supervisord
# drops every program to the frappe user.
ENTRYPOINT ["/usr/local/bin/render-entrypoint.sh"]
CMD ["/usr/bin/supervisord", "-c", "/etc/supervisor/supervisord.conf"]
