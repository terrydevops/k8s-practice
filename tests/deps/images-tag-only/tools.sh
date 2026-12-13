#!/usr/bin/env bash
# Negative fixture (scripts/deps.sh, never run): tool images by tag only. A tag
# can be re-pushed with different content; only a digest names one image.
KUBECONFORM=ghcr.io/yannh/kubeconform:v0.8.0
export PYTHON="python:3.13.13-alpine3.22"
printf 'FROM alpine:3.22\nRUN apk add --no-cache git-daemon\n' | docker build -t x -
