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
RUN npm ci --omit=dev && npm cache clean --force

COPY --from=build /app/dist ./dist

ARG GIT_SHA
ARG BUILD_DATE
ENV GIT_SHA=${GIT_SHA}
ENV BUILD_DATE=${BUILD_DATE}
LABEL org.opencontainers.image.source="https://github.com/angele-os/IUT-Metz-Ange-Excuses-as-A-Service"

USER node
EXPOSE 3000
CMD ["node", "dist/main"]
