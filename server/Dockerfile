FROM golang:1.23-alpine AS build
WORKDIR /src
COPY go.mod ./
RUN go mod download
COPY . .
RUN go mod tidy && CGO_ENABLED=0 go test ./... && CGO_ENABLED=0 go build -trimpath -o /cavey .
FROM alpine:3.21
RUN apk add --no-cache ca-certificates && addgroup -g 10001 cavey && adduser -D -H -u 10001 -G cavey cavey && mkdir /data && chown cavey:cavey /data
COPY --from=build /cavey /usr/local/bin/cavey
USER cavey
ENTRYPOINT ["/usr/local/bin/cavey"]
CMD ["serve"]
