#!/bin/bash

# https://gemini.google.com/app/80015c8c657b658e

docker rm -f uptime-kuma

docker run -d --restart=always \
  -p 3001:3001 \
  -v uptime-kuma:/app/data \
  -v /etc/hosts:/etc/hosts:ro \
  --dns 8.8.8.8 \
  --name uptime-kuma \
  louislam/uptime-kuma:1
