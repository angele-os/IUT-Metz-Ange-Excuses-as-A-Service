# REPONSES — Parties « Sous le capot » (séances 1 à 3)
 
Auteur : Ange Bonkoski — BUT Informatique 3e année, parcours DACS (IUT de Metz)
Dépôt : `IUT-Metz-Ange-Excuses-as-A-Service`
 
Sommaire : [Exercice 01](#exercice-01--containeriser-excuses-as-a-service) · [Exercice 02](#exercice-02--le-pipeline-de-bout-en-bout) · [Exercice 03](#exercice-03--inspection-continue-sabotage)
 
---
 
# Exercice 01 — Containeriser Excuses-as-a-Service
 
## 1. Couches et cache
 
Dans mon Dockerfile, ce qui change **rarement** : `FROM`, `WORKDIR`, `COPY package*.json ./` et `RUN npm ci`. Ces deux dernières ne sont rejouées que quand mes dépendances changent. Ce qui change **à chaque commit** : `COPY . .` et `RUN npm run build`, puisque mon code source change tout le temps.
 
Docker met chaque instruction en cache sous forme de couche. Dès qu'une couche est invalidée (un fichier copié a changé), toutes les couches suivantes sont reconstruites. En copiant d'abord seulement `package*.json`, la couche `npm ci` ne dépend que de ces deux fichiers : modifier le code n'y touche pas. Si je mettais `COPY . .` avant `npm ci`, la moindre modification d'un fichier réinstallerait toutes les dépendances. Je l'ai mesuré : après une modification de `README.md`, `COPY package*.json` et `npm ci` sont `CACHED`, et le build passe de **16,5 s à 1,2 s**.
 
---
 
## 2. `.dockerignore`
 
Sans lui, `COPY . .` enverrait dans le contexte de build, puis dans l'image, tout ce qui se trouve dans le dossier :
- `.env` : mes secrets (par exemple une `DATABASE_URL`) seraient copiés dans une couche de l'image. Comme mon paquet GHCR est public, n'importe qui pourrait les extraire avec `docker history` ou en explorant l'image ;
- `node_modules` : un dossier installé sur ma machine (un Mac ARM64) écraserait celui de `npm ci` fait dans le conteneur Linux, avec des binaires qui ne correspondent pas à l'architecture ;
- `dist`, `coverage`, `*.log` : des résultats d'anciens builds ou de tests, qui alourdissent l'image et peuvent contredire ce que le build régénère ;
- `.git` : tout l'historique du dépôt, et chaque commit invaliderait le cache de `COPY . .`.
 
Avec un `.dockerignore`, le contexte envoyé est passé de **517 ko à 4 ko** dans mes mesures. L'image est plus petite, le build plus rapide, et les secrets n'y entrent pas.
 
---
 
## 3. Image vs conteneur
 
Une **image** est un modèle en lecture seule, fait de couches empilées : c'est ce que j'ai construit avec `docker build` (`excuses`) et poussé sur GHCR. Un **conteneur** est une instance de cette image en cours d'exécution : Docker ajoute par-dessus une fine couche inscriptible et un processus. Je peux lancer plusieurs conteneurs depuis la même image, comme plusieurs processus depuis un même programme.
 
Quand un conteneur s'arrête, il existe toujours (visible avec `docker ps -a`), avec sa couche inscriptible, jusqu'à ce qu'on le supprime avec `docker rm`. Avec `--rm`, comme dans mes commandes, il est supprimé dès son arrêt et tout ce qu'il avait écrit disparaît. L'image, elle, n'est pas modifiée. C'est pour cela que le nom `excuses` peut rester « utilisé » par un conteneur arrêté : j'ai eu l'erreur `Conflict. The container name "/excuses" is already in use` et j'ai dû faire `docker rm -f excuses`.
 
---
 
## 4. `npm ci` vs `npm install`
 
`npm ci` installe **exactement** ce que décrit `package-lock.json` : il supprime d'abord `node_modules`, ne modifie jamais le lockfile, et échoue si `package.json` et `package-lock.json` ne sont pas cohérents. `npm install` peut choisir des versions plus récentes dans les intervalles de `package.json` (par exemple `^12.0.1`) et réécrire le lockfile.
 
`package.json` ne donne que des intervalles de versions. `package-lock.json` fige la version exacte de **toute** l'arborescence, dépendances indirectes comprises, avec leur empreinte d'intégrité. Avec lui, mon build d'aujourd'hui, celui de demain et celui du serveur de CI installent les mêmes versions : c'est ce qui rend un build reproductible. Dans un Dockerfile, c'est essentiel : deux builds du même commit doivent donner la même image.
 
---
 
## 5. La taille
 
Une image de 400 Mo coûte à chaque étape : le `docker push` vers GHCR est plus long (ma première image naïve pesait 140 Mo compressée contre 78,6 Mo pour l'image multi-étapes) et Render doit la télécharger à chaque déploiement, donc chaque mise en ligne et chaque retour arrière sont plus lents. Sur l'instance gratuite, qui s'endort et se réveille, ça allonge aussi le démarrage. Elle occupe aussi plus de place dans le registre et sur chaque machine qui la tire.
 
Une grosse image contient aussi souvent plus de choses inutiles en production (outils de build, dépendances de développement), donc une surface d'attaque plus grande et plus de failles à surveiller. Dans mon cas, le multi-étapes a fait passer l'image de **634 Mo à 374 Mo** : le code compilé `dist/` ne pèse que 160 ko, l'essentiel est l'image de base et les dépendances de production.
 
---
 
## 6. `localhost`
 
Dans un conteneur, `localhost` désigne **le conteneur lui-même** : chaque conteneur a sa propre interface réseau. Mon appli cherche donc Postgres sur le port 5432 de son propre conteneur, où rien n'écoute, et la connexion échoue (`ECONNREFUSED`). En local, ça marchait parce que j'avais publié le port de Postgres (`-p 5432:5432`) sur ma machine, que `localhost` désigne alors.
 
Il faut utiliser à la place le **nom du conteneur** de la base sur le réseau Docker : `db:5432`, comme dans `postgres://postgres:<mdp>@db:5432/excuses`. Sur un réseau défini par l'utilisateur (`excuses-net`), le DNS interne de Docker résout `db`. En production, c'est l'hôte distant de Neon, avec `?sslmode=require`.
 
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
| 01 | `test` (étape `npm test`) | `excuses.service.ts:35` passe `votes += 1` à `votes += 2`. Le test unitaire « incrémente les votes de exactement 1 » attend 3 et reçoit 4. Le test e2e du vote échouerait aussi (1 attendu, 2 reçu), mais il ne tourne pas : `npm test` échoue avant. `security` reste vert, `image` est sauté sur une PR. | **À COMPLÉTER** | **À COMPLÉTER** |
| 02 | aucun sur la PR (Trivy, dans `image`, échoue seulement au merge sur `main`) | `minimist` 1.2.5 est ajouté dans `dependencies`, avec un `package-lock.json` cohérent : `npm ci`, lint, build et tests passent (la lib n'est pas utilisée) et gitleaks ne voit aucun secret. Mon job `image` ne tourne que sur `push`, donc Trivy ne scanne pas la PR. Sur `main`, Trivy doit signaler une faille de `minimist` < 1.2.6 (prototype pollution, CVE-2021-44906) : la dépendance est dans l'image, qui installe avec `npm ci --omit=dev`. | **À COMPLÉTER** | **À COMPLÉTER** |
| 03 | `security` (étape `Scan for secrets`) | `src/integrations/github.ts`, ligne 3, contient un jeton au format `ghp_…` (clé d'accès personnelle GitHub) : gitleaks le détecte et sort en code 1. Le fichier est du TypeScript valide et non importé, donc `test` reste vert ; `image` est sauté sur une PR. | **À COMPLÉTER** | **À COMPLÉTER** |
 
### Patch 4 — `04-piege-qui-passe.patch`
 
- **Prédiction** (le pipeline bloque-t-il le patch ?) : **non**. Le patch remplace `RANDOM()` par `RAND()` à la ligne 21 de `src/excuses/excuses.service.ts`. Le code compile et passe le lint. Aucun test ne touche `findRandom` : le test unitaire remplace `createQueryBuilder` par un mock jamais utilisé, et le test e2e ne contient aucun `GET /excuses/random`. gitleaks ne trouve rien, aucune dépendance n'est ajoutée donc Trivy est vert. Sans smoke test, l'image est publiée, le deploy hook est appelé, et `/version` renvoie le bon sha : `deploy` est vert.
- **Observation prédite** : `/health` et `/excuses` répondent 200, `/excuses/random` répond **500**. `RAND()` est une fonction MySQL, PostgreSQL ne connaît que `RANDOM()` : le log Render devrait afficher une erreur du type `function rand() does not exist`. Observation réelle (code HTTP, message du log) : **À COMPLÉTER**
- **Retour arrière** (deploy hook avec l'`imgURL` du `sha-…` précédent) : **À COMPLÉTER**
- **Avec le smoke test** : prédiction : le job `image` devient rouge à l'étape `Smoke test`, car `curl -f` reçoit un 500 sur `/excuses/random` et sort en code 22. `Push image`, `deploy` et `notify-ok` sont sautés, `notify-ko` envoie le message ❌. Observation réelle : **À COMPLÉTER**
 
### Fiche d'incident — patch 4
 
```markdown
# Fiche d'incident — `/excuses/random` renvoie 500 après le refactor du tirage aléatoire

- **Date / Auteur de la fiche** : 15 décembre 2026 — Ange Bonkoski
- **Commit / PR incriminé** : « refactor: tirage aléatoire » (`04-piege-qui-passe.patch`, branche `sabotage-04`) — PR n° **À COMPLÉTER**
- **Symptôme observé** : `GET /excuses/random` répond HTTP 500 (code et message du log Render à confirmer : **À COMPLÉTER**). `GET /health` et `GET /excuses` répondent normalement, et `/version` affiche le nouveau sha : le site a l'air sain.
- **Job(s) en échec** : aucun dans le pipeline d'origine (`test`, `security`, `image`, `deploy` verts, déploiement terminé). Avec le smoke test : job `image`, étape `Smoke test`.
- **Cause racine** : `src/excuses/excuses.service.ts`, ligne 21 : `.orderBy('RANDOM()')` est devenu `.orderBy('RAND()')`. `RAND()` n'existe pas dans PostgreSQL (c'est la syntaxe de MySQL), la requête échoue à l'exécution.
- **Garde-fou qui aurait dû l'attraper** : un test e2e sur `GET /excuses/random` contre un vrai Postgres, ou le smoke test sur l'image.
- **Pourquoi il est passé** : aucun test ne couvre cette route. Le test unitaire moque `createQueryBuilder` et n'appelle jamais `findRandom`, le test e2e n'appelle pas `/excuses/random`. gitleaks et Trivy ne vérifient pas le comportement, et `/health` ne touche pas la base. C'est un faux négatif de couverture : le pipeline vérifie que le code compile et que le service démarre, pas que cette requête SQL fonctionne.
- **Correctif** : `git apply -R patches/04-piege-qui-passe.patch`, commit « revert: tirage aléatoire », push. En urgence : retour arrière du déploiement en rejouant le deploy hook avec l'`imgURL` du `sha-…` précédent.
- **Action préventive** : ajouter un test e2e `GET /excuses/random` (200 et une excuse non vide), garder le smoke test bloquant avant le push de l'image, et relire avec attention toute PR qui touche une requête SQL.
```
 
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

Je l'ai constaté dès le premier passage de Trivy sur `main` : le scan a échoué avec **22 failles HIGH**, toutes dans `tar` 7.5.22, un paquet embarqué par `npm` dans l'image de base (`usr/local/lib/node_modules/npm/node_modules/tar`). Dans le même rapport, Alpine et mes dépendances (`app/node_modules`) étaient à 0 faille. Ni `npm audit` ni un scan du dépôt n'auraient vu ce problème, puisque ce `tar` ne figure pas dans mon `package-lock.json`. Comme l'application n'utilise pas npm à l'exécution (`CMD ["node", "dist/main"]`), j'ai supprimé npm de l'image finale dans le `Dockerfile`, juste après `npm ci --omit=dev`.
 
### 4. Où placer chaque garde-fou pour `/excuses/random`
 
Règle : chaque contrôle va à l'endroit où l'objet qu'il vérifie existe, et les contrôles rapides et peu chers passent avant les lents.
 
| Garde-fou | Où | Ce qu'il attrape pour `/excuses/random` |
|---|---|---|
| Lint | job `test`, PR + push | erreurs de code évidentes, avant tout le reste |
| Test unitaire | job `test` | la logique du service qui choisit l'excuse (aujourd'hui, `findRandom` n'est pas testé) |
| Test e2e | job `test`, avec un vrai Postgres | la route répond bien, du contrôleur jusqu'à la base, depuis le code source (il manque un test sur `/excuses/random`, ce que le patch 4 a révélé) |
| gitleaks | job `security`, PR + push, en parallèle | un secret dans le dépôt, avant qu'une image soit construite |
| Trivy | job `image`, après le build et avant le push | des failles connues dans l'image |
| Smoke test | job `image`, après Trivy, avant le push | la route sur l'image réellement construite, en mode production, avec les migrations compilées |
 
Le smoke test est le dernier filtre avant la publication : rien n'est poussé sur GHCR ni déployé tant que `curl -f /excuses/random` n'a pas répondu en 200 sur l'image finale.
 
### 5. Patchs 1 à 3 : quel garde-fou les a arrêtés, et pourquoi pas les autres ?
 
- **Patch 1** : arrêté par les **tests** (`npm test`). Le code reste du TypeScript valide : le lint et le build passent. Il ne contient ni secret ni dépendance douteuse, donc gitleaks et Trivy ne voient rien. Le smoke test n'aurait rien vu non plus, car il ne fait que `/health` et `/excuses/random`, jamais un vote. Seul un test qui vérifie la valeur du compteur peut attraper une erreur de logique.
- **Patch 2** : arrêté par **Trivy**, qui compare les versions des paquets de l'image à une base de failles connues. Le patch ne casse aucun comportement : les tests, le lint, le build et le smoke test passent. gitleaks cherche des secrets, pas des versions vulnérables. Comme Trivy est dans le job `image`, il ne voit ce patch qu'au push sur `main`, pas sur une PR.
- **Patch 3** : arrêté par **gitleaks**, qui cherche des motifs de secrets dans les fichiers. Le jeton est une simple chaîne de caractères, le code compile et ne casse rien : les tests, le lint, le build et le smoke test passent. Trivy peut aussi signaler des secrets dans l'image, mais gitleaks l'arrête plus tôt, avant tout build.

Chaque garde-fou regarde une seule chose (un comportement, une version, un motif de secret), et chaque patch ne casse que cette chose.
 
