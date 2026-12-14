FROM golang:1.27.4-alpine as builder
WORKDIR /app

COPY go.mod ./
RUN go mod download

COPY . .
RUN go build -o /gateway .

FROM alpine:latest
WORKDIR /app
COPY --from=builder /gateway /app/gateway

EXPOSE 8080
CMD ["/app/gateway"]
