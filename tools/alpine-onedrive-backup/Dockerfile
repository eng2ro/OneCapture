# Alpine-based OneDrive backup server.
# Runs BusyBox crond in the foreground; on schedule it mirrors /source to OneDrive.
ARG ALPINE_TAG=3
FROM alpine:${ALPINE_TAG}

RUN apk add --no-cache rclone tzdata ca-certificates

COPY bin/onedrive-backup /usr/local/bin/onedrive-backup
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY conf/exclude.list.example /opt/onedrive-backup/exclude.list.example

RUN chmod 0755 /usr/local/bin/onedrive-backup /usr/local/bin/entrypoint.sh \
 && mkdir -p /config /source /var/lib/onedrive-backup

ENV ONEDRIVE_BACKUP_CONF_DIR=/config \
    TZ=UTC

VOLUME ["/config", "/var/lib/onedrive-backup"]

HEALTHCHECK --interval=60s --timeout=5s --start-period=10s \
  CMD pidof crond >/dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["daemon"]
