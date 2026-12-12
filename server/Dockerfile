FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download && go mod verify
COPY . .
RUN CGO_ENABLED=0 go test ./... && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /cavey .

FROM alpine:3.21
RUN apk add --no-cache ca-certificates \
 && addgroup -g 10001 cavey && adduser -D -H -u 10001 -G cavey cavey
COPY --from=build /cavey /usr/local/bin/cavey
USER cavey
ENV CAVEY_DATA=/data CAVEY_LISTEN=:8080
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
  CMD wget -qO- http://127.0.0.1:8080/healthz >/dev/null || exit 1
ENTRYPOINT ["/usr/local/bin/cavey"]
CMD ["serve"]
