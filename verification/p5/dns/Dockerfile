FROM alpine:3.22
RUN apk add --no-cache dnsmasq && apk info -v dnsmasq > /versions.txt
ENTRYPOINT ["dnsmasq", "--keep-in-foreground", "--conf-file=/etc/dnsmasq.d/p5.conf"]
