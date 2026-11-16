# F1 Live Timing — référence pour l’application

Vérification : 7 octobre 2026. Source des données : `livetiming.formula1.com`. LiveF1 sert de documentation et de référence de parseurs ; son utilisation comme dépendance n’est pas obligatoire.

## Portée et preuve

Le service expose des archives HTTP et un flux live. Un sujet documenté n’est pas nécessairement publié dans chaque session, accessible sans authentification ou identique d’une année à l’autre.

Contrôle direct réalisé sur la course de Spa 2024 : l’index officiel déclare 29 sujets ; les 27 fichiers JSON non compressés correspondants ont été téléchargés et examinés. `PitLaneTimeCollection` est déclaré mais son instantané contient un objet `PitTimes` vide. Les contenus de `Position.z` et `CarData.z` n’ont pas été téléchargés dans cette vérification ; leur décodage et leurs canaux ont été examinés dans le code FastF1. Aucune réception live pendant une session active n’a été testée.

Le catalogue LiveF1 énumère 34 sujets. Les cinq sujets supplémentaires `OvertakeSeries`, `DriverScore`, `SPFeed`, `PitStopSeries`, `PitStop` ne figurent pas dans l’index de Spa 2024 : leurs schémas et leur présence dans les autres sessions doivent être vérifiés.

## Accès aux archives

1. Chercher les événements et les sessions dans `/static/{année}/Index.json`. La documentation décrit aussi `/static/Index.json` pour les années : vérifier sa disponibilité plutôt que le supposer obligatoire.
2. Réutiliser le `Path` retourné pour la session. Ne pas construire les chemins depuis un nom de circuit : reports, tests et variantes de noms peuvent casser cette méthode.
3. Lire `/static/{Path}/Index.json`.
4. Inspecter `Feeds` et suivre les `KeyFramePath` et `StreamPath` réels de chaque sujet.
5. Lire l’instantané `.json` pour un état ; lire `.jsonStream` pour les changements horodatés. Un instantané récupéré après la course ne permet pas de reconstituer à lui seul les états antérieurs.

Exemple directement vérifié :

`https://livetiming.formula1.com/static/2024/2024-07-28_Belgian_Grand_Prix/2024-07-28_Race/Index.json`

Les fichiers peuvent commencer par un BOM UTF-8. Les flux archivés comportent un préfixe temporel avant le contenu JSON : séparer ce préfixe avant le décodage. Dans le parseur FastF1 examiné, sa longueur est de 12 caractères. Cette convention doit être validée avec chaque format reçu.

## Accès live

Le client FastF1 examiné utilise SignalR Core :

- négociation : `https://livetiming.formula1.com/signalrcore/negotiate` ;
- connexion : `wss://livetiming.formula1.com/signalrcore` ;
- abonnement : méthode `Subscribe`, avec les noms de sujets ;
- mises à jour : messages de sujet, contenu et temps ; l’état initial éventuel est traité séparément.

Ce protocole n’est pas un simple téléchargement HTTP ni un WebSocket de JSON arbitraire. Employer un client SignalR Core compatible ou implémenter négociation, handshake et trames.

Attention : le code LiveF1 récupéré référence encore `/signalr/`, alors que le client FastF1 examiné utilise `/signalrcore`. La documentation LiveF1 est utile pour les sujets, mais ses exemples ne doivent pas être copiés comme garantie de compatibilité live actuelle.

L’authentification peut conditionner la présence des données. FastF1 avertit qu’un accès sans authentification peut être vide ou partiel ; l’ingesteur OpenF1 documente un jeton F1 TV pour la télémétrie live. Ne jamais considérer l’absence de messages comme une valeur nulle mesurée.

## Catalogue des sujets

Statut : **observé** = contenu JSON examiné dans Spa 2024 ; **parseur** = définition technique examinée, sans téléchargement de ce contenu ; **à vérifier** = catalogue seulement pour cette vérification. Les observations historiques ne garantissent pas l’accès live.

| Sujet | Données et rôle | Statut / précaution |
|---|---|---|
| `SessionInfo` | Événement, circuit, pays, type, nom, clé, dates, décalage GMT, chemin de session. | Observé. Métadonnées pour la sélection. |
| `ArchiveStatus` | État de constitution de l’archive. | Observé. `Complete` dans l’exemple. |
| `SessionStatus` | État de déroulement de la session. | Observé. Ne pas confondre avec le drapeau piste. |
| `SessionData` | Séries UTC des tours et états de session/piste. | Observé. Contexte de chronologie. |
| `TrackStatus` | Code et message d’état global de piste. | Observé. Détails locaux dans les messages de direction de course. |
| `ExtrapolatedClock` | `Utc`, temps `Remaining`, indicateur `Extrapolating`. | Observé. Compte à rebours, pas origine du replay. |
| `Heartbeat` | Horloge UTC du service. | Observé. Supervision du flux. |
| `LapCount` | `CurrentLap`, `TotalLaps`. | Observé. Compteur global, distinct des tours de chaque pilote. |
| `DriverList` | Numéro, noms, abréviation, équipe, couleur et autres métadonnées publiées. | Observé. Préserver les champs optionnels. |
| `TimingData` | Position, écarts, tours, arrêts, secteurs, segments, dernier/meilleur tour, vitesses aux points de mesure, états en piste/stands/abandon. | Observé. Messages partiels et corrections. |
| `TimingDataF1` | Autre sujet de chronométrage F1. | Observé. Très proche de `TimingData` dans l’exemple ; ne pas fusionner aveuglément. |
| `TimingAppData` | Données par pilote/relais : compound, neuf/usagé, `TotalLaps`, `StartLaps`, numéro/temps de tour ; `GridPos` observé. | Observé. `TotalLaps` inclut les autres sessions selon FastF1. |
| `TimingStats` | Meilleur tour personnel, meilleurs secteurs, meilleures vitesses et positions correspondantes. | Observé. Statistiques de session. |
| `LapSeries` | Historique `LapPosition` par numéro de pilote. | Observé. Évolution des places. |
| `TopThree` | Présentation du top trois. | Observé. Ce n’est pas une classification officielle définitive. |
| `DriverRaceInfo` | `Position`, `Gap`, `Interval`, `PitStops`, `Catching`, `OvertakeState`, `IsOut`. | Observé. Pas de mesure de carburant/accélération établie ici. |
| `Position.z` | UTC, pilote, coordonnées X/Y/Z et état de position. | Parseur FastF1. Ce ne sont pas latitude/longitude. |
| `CarData.z` | Canaux de régime, vitesse, rapport, accélérateur, frein et code historiquement DRS. | Parseur FastF1. Interprétation 2026 à valider. |
| `TyreStintSeries` | Résumé des relais par pilote et informations de pneus. | Observé. Ne pas supposer les mêmes conventions que `TimingAppData`. |
| `CurrentTyres` | Compound et indicateur neuf du pneu courant. | Observé. Aucune mesure d’usure/température dans l’exemple. |
| `PitLaneTimeCollection` | Informations temporelles liées aux stands. | Observé mais `PitTimes` vide. Historique du flux à examiner. |
| `PitStopSeries` | Série d’arrêts ; parseur LiveF1 pour des objets `PitStop`. | À vérifier sur une session qui le publie. |
| `PitStop` | Sujet dédié aux arrêts. | À vérifier : ne pas promettre une durée d’immobilisation. |
| `WeatherData` | Air/piste, humidité, pression, pluie, direction/vitesse du vent. | Observé. Pluie est un indicateur, pas une intensité. |
| `WeatherDataSeries` | Série horodatée des observations météo. | Observé. Alternative pour l’historique. |
| `RaceControlMessages` | Messages UTC, catégorie, texte, drapeau, portée, secteur, pilote/tour selon événement. | Observé. Source des investigations, pénalités et annonces. |
| `TlaRcm` | Message condensé et horodatage. | Observé. Aucun audio dans l’objet examiné. |
| `TeamRadio` | Captures : UTC, pilote, chemin d’un clip audio. | Observé. Extraits publiés, pas radio intégrale. |
| `AudioStreams` | Métadonnées et adresses de flux audio/commentaire. | Observé. Accès média distinct de l’accès aux métadonnées. |
| `ContentStreams` | Métadonnées de contenus éditoriaux associés. | Observé. Pas la télémétrie. |
| `ChampionshipPrediction` | Points/positions actuels et projetés, pilotes et équipes. | Observé. Projection à distinguer d’un résultat officiel. |
| `OvertakeSeries` | Sujet annoncé pour les dépassements. | À vérifier : disponibilité et définition d’un dépassement. |
| `DriverScore` | Sujet annoncé de scores pilotes. | À vérifier : aucune métrique fiable établie. |
| `SPFeed` | Sujet spécialisé annoncé. | À vérifier : schéma et signification inconnus ici. |

## Champs techniques à conserver

### Pneus

Dans `TimingAppData`, conserver les observations de chaque relais, leur temps et les changements rétrospectifs. `New` peut être une chaîne comme `"true"` ou un booléen ailleurs : normaliser explicitement. Une chaîne `"false"` ne doit pas devenir vraie par simple conversion booléenne.

`TotalLaps` décrit l’âge cumulé selon FastF1. `StartLaps` est encore marqué incertain dans son parseur : ne pas l’utiliser comme contrat universel. Ne pas additionner `TotalLaps` et les tours du relais si le premier les inclut déjà. Le numéro du relais n’est pas l’identifiant unique du train. Ni le stock de pneus restant, ni les restitutions, ni l’usure physique ne sont établis par ces sujets.

### Télémétrie

Correspondances observées dans le parseur FastF1 : `Channels["0"]` régime moteur ; `"2"` vitesse ; `"3"` rapport ; `"4"` accélérateur ; `"5"` frein ; `"45"` code historiquement DRS. Les noms et valeurs du canal 45 demandent une vérification spécifique au règlement 2026. Garder la valeur brute et une table d’interprétation versionnée.

La documentation technique FastF1 indique vitesse en km/h, accélérateur en pourcentage et frein ramené à un booléen. Les canaux disponibles ne constituent pas un accès à toute la télémétrie interne des équipes.

### Positions

FastF1 décrit les coordonnées comme des dixièmes de mètre depuis 2020. Vérifier cette convention avec la calibration des circuits avant de changer l’échelle de l’application. Les échantillons de position et de télémétrie ne sont pas synchronisés : les aligner sur l’UTC, avec interpolation bornée et signalement des trous. Ne pas interpoler un trajet à travers une longue absence de données.

### Classement et secteurs

Préserver les écarts textuels : `+1 LAP` n’est pas une durée. Conserver séparément position, écart au leader et intervalle au pilote précédent. Les indicateurs `OverallFastest`/`PersonalFastest` peuvent servir aux couleurs ; le sens des codes numériques des segments reste à valider. Les temps et le nombre de tours peuvent être corrigés après publication.

### État de piste

Codes documentés par FastF1 : 1 piste libre ; 2 jaune ; 4 Safety Car ; 5 rouge ; 6 VSC déployée ; 7 VSC en fin de procédure. Ne pas inventer le sens de 3. Les codes de `TrackStatus` sont distincts des codes `Status` des secteurs, positions ou lignes de chronométrage.

## Traitement commun au live et au replay

- Garder une enveloppe interne avec session, sujet, temps UTC lorsqu’il existe, temps de flux/session, heure de réception, payload brut et provenance.
- Distinguer temps relatif du fichier, UTC des mesures, temps de session et temps de réception. Ne pas recalculer tous les timestamps à partir de l’horaire théorique de départ.
- Pour `.z`, retirer l’enveloppe JSON, décoder le Base64, décompresser le DEFLATE brut, puis lire le JSON. Ne pas appliquer ce décodage aux autres sujets.
- Fusionner les mises à jour par sujet, pilote et sous-identifiant. Une clé absente conserve l’état précédent ; une suppression explicite nécessite son propre traitement.
- Certaines collections passent de listes à dictionnaires indexés ; traiter ce changement sans perdre les anciennes entrées.
- Prendre en charge les marqueurs `_deleted`, les corrections, les doublons et les messages retardés. Journaliser les champs inconnus plutôt que les interpréter arbitrairement.
- Au changement de session : annuler téléchargements et connexions précédents, vider l’état actif et charger les nouveaux pilotes/métadonnées.
- Après une reconnexion, utiliser un nouvel état initial lorsque fourni ; marquer les trous et ne pas supposer qu’ils seront tous rejoués.
- Pour avancer/reculer : conserver un journal d’événements et des états de référence périodiques. Rejouer depuis un état précédant la cible ; ne pas réutiliser l’état final pour un instant passé.
- Séparer état sportif, animation des marqueurs et affichage SwiftUI. Une mise à jour de télémétrie ne doit pas forcer la reconstruction de toute la vue.

Ces points décrivent l’architecture recommandée pour notre application, pas des garanties contractuelles du service F1.

## Priorités pour CircuitView

Première étape : `SessionInfo`, `DriverList`, `Position.z`, `TimingData`, `TimingAppData`, `TrackStatus`, `SessionStatus`, `LapCount`. Ensuite : télémétrie, météo, direction de course et radios. Chaque sujet supplémentaire dépend de l’index réel.

Conserver l’API actuelle du serveur et des modèles Swift stables pendant la conversion. Valider positions/calibration, écarts, âge pneus et reprise de lecture sur une session connue. `GridPos` observé est intéressant, mais sa valeur ne remplace pas automatiquement une grille définitive après pénalités. Les métadonnées sportives finales peuvent demander une autre source.

## Données qui ne sont pas établies comme disponibles

Quantité de carburant, températures/pressions/usure des pneus, état de batterie et déploiement ERS complets, commandes détaillées d’aéro active, identifiants de tous les trains et restitutions, audio intégral des équipes. Une description générique dans LiveF1 ne suffit pas à les considérer disponibles. L’âge en tours n’est pas une mesure d’usure.

Le flux ne remplace pas nos tracés FIA, les virages, les zones DRS historiques, les garages ou les zones de pitstop extraites des documents. Les résultats et projections du timing peuvent différer de la classification finale après décisions sportives.

## Sources et reprise du travail

- [Catalogue LiveF1](https://livef1.goktugocal.com/livetimingf1/data_topics.html)
- [Organisation des fichiers et index](https://livef1.goktugocal.com/livetimingf1/f1_data.html)
- [Sources LiveF1 et Jolpica](https://livef1.goktugocal.com/user_guide/data_sources.html)
- [Parseur LiveF1 examiné](https://github.com/GoktugOcal/LiveF1/blob/main/livef1/data_processing/parse_functions.py)
- [Constantes LiveF1 examinées](https://github.com/GoktugOcal/LiveF1/blob/main/livef1/utils/constants.py)
- [Client LiveF1 examiné](https://github.com/GoktugOcal/LiveF1/blob/main/livef1/adapters/realtime_client.py)
- [Parseur FastF1 examiné](https://github.com/theOehrly/Fast-F1/blob/main/fastf1/_api.py)
- [Client SignalR Core FastF1 examiné](https://github.com/theOehrly/Fast-F1/blob/main/fastf1/livetiming/client.py)
- [Ingestion live OpenF1 et authentification](https://github.com/br-g/openf1/blob/main/src/openf1/services/ingestor_livetiming/real_time/README.md)
- [Index officiel Spa 2024 vérifié](https://livetiming.formula1.com/static/2024/2024-07-28_Belgian_Grand_Prix/2024-07-28_Race/Index.json)

Pour une prochaine modification, fournir ce document avec la version actuelle de CircuitView et de sa couche réseau. Revalider l’accès live et les conventions 2026 avant de produire le client définitif. La référence documente la faisabilité technique ; les droits de diffusion publique restent une question distincte.
