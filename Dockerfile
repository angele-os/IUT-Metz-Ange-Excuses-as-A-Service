# ---------- Étape 1 : build ----------
FROM node:24-alpine AS build
WORKDIR /app

COPY package*.json ./
RUN npm ci

COPY . .
RUN npm run build

# ---------- Étape 2 : image finale ----------
FROM node:24-alpine
WORKDIR /app
ENV NODE_ENV=production

COPY package*.json ./
# npm n'est pas utile à l'exécution (CMD node dist/main). On le retire de l'image finale :
# le paquet `tar` qu'il embarque (usr/local/lib/node_modules/npm) portait 22 failles HIGH repérées par Trivy.
RUN npm ci --omit=dev && npm cache clean --force \
 && rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx

COPY --from=build /app/dist ./dist

ARG GIT_SHA
ARG BUILD_DATE
ENV GIT_SHA=${GIT_SHA}
ENV BUILD_DATE=${BUILD_DATE}
LABEL org.opencontainers.image.source="https://github.com/angele-os/IUT-Metz-Ange-Excuses-as-A-Service"

USER node
EXPOSE 3000
CMD ["node", "dist/main"]
