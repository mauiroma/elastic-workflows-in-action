FROM node:22-alpine
WORKDIR /app
COPY --chown=node:node server.js ./
COPY --chown=node:node public ./public
RUN chmod 644 server.js && chmod -R a+rX public
ENV NODE_ENV=production PORT=8080
USER node
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s \
  CMD wget -qO- http://127.0.0.1:8080/healthz || exit 1
CMD ["node", "server.js"]