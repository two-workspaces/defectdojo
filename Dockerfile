# DefectDojo from its official images, pinned. Bump BOTH tags together to upgrade: the
# web service applies the migrations on its next boot, then the worker starts.
#
# The CSS and JavaScript (Tailwind build, yarn packages, collectstatic) exist only in
# upstream's nginx image; copying them in lets uWSGI serve the whole site from one
# service instead of running nginx as a third container.
FROM defectdojo/defectdojo-nginx:3.6.1 AS static

FROM defectdojo/defectdojo-django:3.6.1

USER root
COPY --from=static /usr/share/nginx/html/static/ /app/static/
COPY railway/ /usr/local/share/railway/
# upstream's optional settings hook, read after settings.dist.py, and the password hasher it names
COPY railway/local_settings.py /app/dojo/settings/local_settings.py
COPY railway/railway_hashers.py /app/dojo/railway_hashers.py
# The slim Debian base has no /etc/mime.types, so uWSGI would serve CSS and JS without a
# content type (and browsers refuse them with nosniff). Write one from Python's table.
RUN python3 -c "import mimetypes as m; m.init(); t = {}; [t.setdefault(v, []).append(k[1:]) for k, v in m.types_map.items()]; print(''.join(f'{v} {\" \".join(sorted(e))}\n' for v, e in sorted(t.items())), end='')" > /etc/mime.types \
 && grep -q '^text/css css' /etc/mime.types && grep -q 'javascript.* js' /etc/mime.types \
 && chmod 0755 /usr/local/share/railway/entrypoint.sh \
 && bash -n /usr/local/share/railway/entrypoint.sh \
 && python3 -m py_compile /usr/local/share/railway/check.py /usr/local/share/railway/notice.py /app/dojo/settings/local_settings.py /app/dojo/railway_hashers.py \
 && chmod 0644 /app/dojo/settings/local_settings.py /app/dojo/railway_hashers.py

# Railway terminates TLS at its edge and sends X-Forwarded-Proto: trust it, so Django
# knows the site is https (CSRF origin check, Secure cookies). Uploaded files go to the
# volume. The uWSGI process count follows the service's memory unless set. Two malloc
# arenas instead of one per thread keep the threaded uWSGI workers from fragmenting memory.
ENV DD_SECURE_PROXY_SSL_HEADER=True \
    DD_SESSION_COOKIE_SECURE=True \
    DD_CSRF_COOKIE_SECURE=True \
    DD_MEDIA_ROOT=/data/media \
    DD_STATIC_ROOT=/app/static \
    DD_CELERY_BEAT_SCHEDULE_FILENAME=/tmp/celerybeat-schedule \
    DD_UWSGI_NUM_OF_PROCESSES=auto \
    DD_UWSGI_NUM_OF_THREADS=4 \
    MALLOC_ARENA_MAX=2

# Starts as root to prepare the volume, then drops to upstream's defectdojo user.
ENTRYPOINT ["/usr/local/share/railway/entrypoint.sh"]
CMD []
