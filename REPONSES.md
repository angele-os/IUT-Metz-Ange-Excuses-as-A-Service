# REPONSES — Parties « Sous le capot » (séances 1 à 3)

Auteur : Ange Bonkoski — BUT Informatique 3e année, parcours DACS (IUT de Metz)
Dépôt : `IUT-Metz-Ange-Excuses-as-A-Service`

Sommaire : [Exercice 01](#exercice-01--containeriser-excuses-as-a-service) · [Exercice 02](#exercice-02--le-pipeline-de-bout-en-bout) · [Exercice 03](#exercice-03--inspection-continue-sabotage)

---

# Exercice 01 — Containeriser Excuses-as-a-Service

> **À COMPLÉTER avant le rendu** : les 6 questions de la Partie B de l'exercice 01 ne sont pas dans mes notes. Copie ici l'énoncé de chacune, puis ses réponses. Les mesures et constats de mon compte rendu (images de 634 Mo à 374 Mo, 16,5 s à 1,2 s grâce au cache, `localhost` vs `db:5432`, secrets hors de l'image) sont une bonne base.

---

# Exercice 02 — Le pipeline de bout en bout

Pipeline : `.github/workflows/ci.yml` (jobs `test` → `image` → `deploy` → `notify-ok` / `notify-ko`)

## 1. `actions/checkout` et `actions/setup-node`

**`actions/checkout`** : le runner GitHub est une machine virtuelle neuve à chaque job, elle ne contient pas mon code. `checkout` clone le dépôt, au commit qui a déclenché le workflow, dans le dossier de travail du runner. Sans lui, `npm ci` ne trouve ni `package.json` ni `package-lock.json` et échoue. Il est aussi nécessaire dans le job `image`, car `docker build` a besoin du `Dockerfile` et du code source.

**`actions/setup-node`** : il installe la version de Node demandée (ici `node-version: 24`), l'ajoute au `PATH` du runner, et avec `cache: npm` il sauvegarde et restaure le cache npm en s'appuyant sur le hash du lockfile, ce qui accélère les `npm ci` suivants.

Si je retirais `setup-node`, le job utiliserait la version de Node préinstallée sur l'image du runner. Ce n'est pas forcément la 24, et elle peut changer quand GitHub met à jour l'image. Les tests ne seraient donc plus faits dans le même environnement que la production, et je perdrais le cache npm.

---

## 2. Tag `sha-…` vs `latest`

Un tag `sha-f449407` désigne toujours la même image, construite à partir d'un commit précis. Il est immuable et traçable : le tag correspond au commit, et la route `/version` renvoie ce même sha. `latest` est un tag mobile : il change à chaque publication, donc on ne sait pas quelle version tourne réellement en production, et on ne peut pas revenir en arrière de façon fiable.

Le retour arrière devient possible parce que chaque version reste disponible sur GHCR. Pour revenir en arrière, il suffit de rejouer le deploy hook avec le tag d'une ancienne image. Je l'ai fait : j'ai redéployé l'ancienne image `e64b753`, `/version` a affiché `{"commit":"local","builtAt":null}` (image d'avant l'ajout des `ARG`), puis j'ai redéployé `sha-f449407` et `/version` a de nouveau affiché `f449407`.

---

## 3. `GITHUB_TOKEN` vs PAT

Le `GITHUB_TOKEN` est créé automatiquement par GitHub pour chaque exécution, il expire à la fin du job, et ses droits sont limités au dépôt et à ce que déclare `permissions:` (ici `packages: write` et `contents: read`). Il n'y a rien à stocker, à renouveler ni à révoquer. Un PAT est lié à mon compte, il vit longtemps, il a souvent des droits larges (par exemple `write:packages` sur tous mes paquets) et il faut le conserver dans un secret. S'il fuite, il reste valable jusqu'à ce que je le révoque.

Limites du `GITHUB_TOKEN` : il ne vaut que pour le dépôt courant, pour la durée du job, et avec les permissions déclarées. Je l'ai constaté : mon premier push a échoué avec `error from registry: permission_denied: write_package`. Le paquet avait été créé à l'exercice 01 avec un PAT et n'était pas relié au dépôt. J'ai dû l'autoriser dans **Package settings → Manage Actions access**, en ajoutant le dépôt avec le rôle **Write**.

---

## 4. Secrets et variables

`RENDER_DEPLOY_HOOK` est un **secret** parce que son URL contient une clé : quiconque la possède peut déclencher un déploiement sur mon service, et choisir l'image avec `imgURL`. GitHub la chiffre, la masque dans les logs et ne permet plus de la relire après sa création. `APP_URL` est une **variable** : c'est l'adresse publique du service, qui n'a rien de confidentiel et que je veux pouvoir relire et modifier facilement (`${{ vars.APP_URL }}`).

Si le deploy hook fuite, quelqu'un peut redéployer mon service, avec une autre image que la mienne. Il faut alors le régénérer dans Render (**Regenerate**), ce qui invalide l'ancienne URL, puis mettre à jour le secret `RENDER_DEPLOY_HOOK` dans GitHub.

---

## 5. CI vs CD, livraison continue vs déploiement continu

Le job `test` est de l'**intégration continue** (CI) : à chaque pull request et à chaque push sur `main`, il vérifie automatiquement le code avec `lint`, `build`, `test` et `test:e2e`, contre un vrai Postgres. Les jobs `image` et `deploy` relèvent de la **livraison et du déploiement continus** (CD) : `image` fabrique l'artefact (l'image Docker `sha-…` publiée sur GHCR) et `deploy` le met en production sur Render.

- **Livraison continue** : l'image est toujours prête à être déployée, mais le passage en production attend un geste humain (une validation, un clic).
- **Déploiement continu** : la production se met à jour toute seule dès que les tests passent.

Mon pipeline fait du **déploiement continu** : un merge sur `main` enchaîne `test → image → deploy` sans aucune commande manuelle, puis vérifie que `/version` renvoie bien le sha attendu. Les garde-fous sont la pull request, le check `test` exigé avant de pouvoir fusionner, et les jobs qui ne s'exécutent que si les précédents ont réussi.

---

## 6. `if: failure()` au niveau du job

`notify-ko` est un **job séparé**, avec `needs: [test, image, deploy]`. Par défaut, un job est sauté si l'un des jobs dont il dépend a échoué. Avec `if: failure()` au niveau du job, il s'exécute justement dans ce cas : GitHub le lance quand un des jobs listés dans `needs` a échoué.

Dans un step, ça ne fonctionnerait pas. Ce job ne démarrerait jamais, puisque ses dépendances ont échoué et qu'il serait sauté avant d'arriver au step. Et dans un step, `failure()` ne regarde que les steps précédents du même job, pas les autres jobs du pipeline.

Sur une pull request où les tests passent, `image` et `deploy` sont sautés : un job sauté n'est pas un échec, donc `failure()` reste faux et `notify-ko` ne se déclenche pas. J'ai vérifié le cas d'échec en cassant volontairement `npm run lint` en `npm run lintt` : le job `test` est passé au rouge et le message ❌ est arrivé dans Discord avec le lien du run.

---

# Exercice 03 — Inspection continue, Sabotage

Pipeline : `.github/workflows/ci.yml` (jobs `test` et `security` → `image` → `deploy` → `notify-ok` / `notify-ko`)

> Les parties marquées **À COMPLÉTER** demandent d'observer les vrais pipelines (onglet Actions, site, logs Render). Remplace-les par tes constats avant le rendu.

## Partie A — Prédictions et constats

### Patchs 1 à 3

| Patch | Job qui va échouer (prédiction) | Pourquoi | Constat (job, ligne de log, cause) | Prédiction juste ? |
|---|---|---|---|---|
| 01 | **À COMPLÉTER** | **À COMPLÉTER** | **À COMPLÉTER** | **À COMPLÉTER** |
| 02 | **À COMPLÉTER** | **À COMPLÉTER** | **À COMPLÉTER** | **À COMPLÉTER** |
| 03 | **À COMPLÉTER** | **À COMPLÉTER** | **À COMPLÉTER** | **À COMPLÉTER** |

### Patch 4 — `04-piege-qui-passe.patch`

- **Prédiction** (le pipeline bloque-t-il le patch ?) : **À COMPLÉTER**
- **Route cassée, code HTTP, message d'erreur du log Render** : **À COMPLÉTER**
- **Retour arrière** (deploy hook avec l'`imgURL` du `sha-…` précédent) : **À COMPLÉTER**
- **Avec le smoke test** (prédiction : job rouge, pas de push ni de déploiement) : **À COMPLÉTER**

### Fiche d'incident — patch 4

À remplir avec le modèle du `README.md` de la branche `sabotage` (la cause racine cite un fichier et une ligne) : **À COMPLÉTER**

## Partie B — Sous le capot

### 1. Tag déplacé : le risque d'un `uses: …@v6`, et pourquoi un SHA est plus sûr

Un tag Git (`v6`) est un simple pointeur, que son mainteneur (ou quelqu'un qui lui a volé ses accès) peut déplacer vers un autre commit. Avec `uses: docker/build-push-action@v6`, GitHub résout le tag à chaque exécution : si le tag a été déplacé vers un commit compromis, mon pipeline exécute le code de l'attaquant sans que mon fichier ait changé d'une ligne. Ce code tourne dans mon job, avec accès au `GITHUB_TOKEN` (ici `packages: write`), aux secrets passés au job et au contenu du dépôt.

Un SHA de commit complet (40 caractères) est calculé à partir du contenu du commit : on ne peut pas le « déplacer » vers du code différent. Si je l'épingle, j'exécute exactement le code que j'ai relu, à chaque fois. Le commentaire `# v7.4.0` à côté du SHA sert à la lisibilité, et la mise à jour devient une décision explicite (une PR, par exemple via Dependabot), pas un effet de bord silencieux. Le même mécanisme a touché Trivy en mars 2026 : des tags de `trivy-action` ont été réécrits vers du code qui volait des secrets de CI.

### 2. Faux positif vs faux négatif

- **Faux positif** : l'outil signale un problème qui n'en est pas un.
  - gitleaks : une fausse clé d'API écrite dans un fichier de test ou d'exemple est détectée comme un vrai secret.
  - Trivy : une CVE HIGH est signalée dans un paquet présent dans l'image mais que mon appli n'appelle jamais, ou pour laquelle aucun correctif n'existe encore. Le pipeline passe au rouge alors que le risque réel est faible.
- **Faux négatif** : l'outil ne voit pas un vrai problème.
  - gitleaks : un secret sans format reconnaissable (un mot de passe maison comme `hunter2`, un jeton interne), ou un secret présent seulement dans l'historique Git alors que `gitleaks dir` ne scanne que l'arbre courant.
  - Trivy : une faille trop récente pour être dans sa base de données, ou une bibliothèque copiée dans l'image sans métadonnées de paquet.

Le plus dangereux ici est le **faux négatif** : le pipeline reste vert, donc il rassure, et comme mon pipeline fait du déploiement continu, ce qu'il laisse passer arrive directement en production. Un faux positif coûte du temps (et, à force, il pousse à ignorer ou désactiver l'alerte, ce qui est un risque indirect), mais il est visible et se corrige ; un faux négatif ne se voit pas.

### 3. Tester l'image et pas seulement le code source

`npm audit` examine le `package-lock.json` du dépôt : c'est la liste de dépendances que j'ai écrite, devDependencies comprises. L'image que je publie contient autre chose : le système (paquets Alpine comme `openssl` ou `musl`), le runtime Node et npm eux-mêmes, et seulement les dépendances de production (`npm ci --omit=dev`). Les failles du système de base ou de Node n'apparaissent pas dans `npm audit`, alors que les failles des devDependencies y apparaissent alors qu'elles ne sont pas dans l'image. Trivy sur l'image teste donc exactement l'artefact qui sera déployé. L'idée est de tester ce qu'on livre. Les deux se complètent : `npm audit` ou `trivy fs` donnent un retour rapide sur le dépôt, Trivy sur l'image est le dernier contrôle avant la publication.

### 4. Où placer chaque garde-fou pour `/excuses/random`

Règle : chaque contrôle va à l'endroit où l'objet qu'il vérifie existe, et les contrôles rapides et peu chers passent avant les lents.

| Garde-fou | Où | Ce qu'il attrape pour `/excuses/random` |
|---|---|---|
| Lint | job `test`, PR + push | erreurs de code évidentes, avant tout le reste |
| Test unitaire | job `test` | la logique du service qui choisit l'excuse |
| Test e2e | job `test`, avec un vrai Postgres | la route répond bien, du contrôleur jusqu'à la base, depuis le code source |
| gitleaks | job `security`, PR + push, en parallèle | un secret dans le dépôt, avant qu'une image soit construite |
| Trivy | job `image`, après le build et avant le push | des failles connues dans l'image |
| Smoke test | job `image`, après Trivy, avant le push | la route sur l'image réellement construite, en mode production, avec les migrations compilées |

Le smoke test est le dernier filtre avant la publication : rien n'est poussé sur GHCR ni déployé tant que `curl -f /excuses/random` n'a pas répondu en 200 sur l'image finale.

### 5. Patchs 1 à 3 : quel garde-fou les a arrêtés, et pourquoi pas les autres ?

**À COMPLÉTER** après avoir observé les trois constats (la réponse dépend du contenu des patchs).
