FROM alpine:3.22
RUN apk add --no-cache transmission-daemon transmission-remote transmission-extra coreutils
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh
EXPOSE 9091 51413
ENTRYPOINT ["/entrypoint.sh"]
