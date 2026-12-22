FROM alpine:3.23
RUN apk add --no-cache asterisk asterisk-curl asterisk-opus && mkdir -p /run/asterisk && chown asterisk:asterisk /run/asterisk \
    && rm -f /etc/asterisk/pjsip.conf
COPY *.conf /etc/asterisk/
RUN chown -R root:asterisk /etc/asterisk && chmod 0750 /etc/asterisk && chmod 0640 /etc/asterisk/*
COPY start.sh /usr/local/bin/linea-o2
COPY health.sh /usr/local/bin/linea-o2-health
HEALTHCHECK --interval=60s --timeout=10s --start-period=30s --retries=3 CMD ["/bin/sh", "/usr/local/bin/linea-o2-health"]
ENTRYPOINT ["/bin/sh", "/usr/local/bin/linea-o2"]
