FROM alpine:3.23
RUN apk add --no-cache asterisk && mkdir -p /run/asterisk && chown asterisk:asterisk /run/asterisk
COPY --chown=asterisk:asterisk *.conf /etc/asterisk/
COPY start.sh /usr/local/bin/linea-pbx
USER asterisk
ENTRYPOINT ["/bin/sh", "/usr/local/bin/linea-pbx"]
