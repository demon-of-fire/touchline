FROM golang:1.22-alpine AS build
WORKDIR /app
COPY go.mod go.sum ./
RUN go mod download
COPY *.go ./
RUN CGO_ENABLED=0 go build -o server .

FROM alpine:3.19
RUN apk add --no-cache ca-certificates
WORKDIR /app
COPY --from=build /app/server .
RUN mkdir -p /app/worlds
EXPOSE 8080
ENV PORT=8080
ENV WORLDS_DIR=/app/worlds
CMD ["./server"]
