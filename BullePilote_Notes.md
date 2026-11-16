# Bulle élargie du pilote

Remplacer CircuitView.swift. Garder CircuitIdentityResolver.swift dans le Target. Aucun autre fichier n’est nécessaire pour les secteurs, les pneumatiques et le rythme.

La hauteur reste de 94 points. Les trois sections affichent : identité, trois secteurs, puis une page d’information. Le nom complet tient sur deux lignes avec réduction automatique de la police.

## Secteurs et résultat du tour

Chaque secteur reçu affiche son temps et un trait coloré. Le temps clignote dans cette couleur pendant une seconde réelle, puis revient au gris. Les couleurs sont déterminées par les meilleurs temps connus à l’instant du secteur : violet pour le meilleur global (égalité à 0,5 ms près), vert pour une amélioration personnelle, jaune sinon. Aucun secteur futur n’est montré en relecture.

Le contour de la section se dessine à la fin du tour et utilise le classement du temps au tour complet, indépendamment de la couleur de chacun des secteurs. Il disparaît après cinq secondes de temps de session, ou à réception du premier secteur d’un tour suivant. La remise à zéro fonctionne aussi quand le prochain début de tour n’est pas encore renseigné par l’API.

Les horaires des secteurs sont reconstitués depuis le début du tour et les durées cumulées, comme dans le lecteur existant. La précision dépend donc de ces données. Les données de tours actuellement chargées ne donnent pas un historique complet des tours supprimés par la direction de course.

## Pages tournantes

Une page change toutes les 30 secondes réelles, avec un fondu de 0,5 seconde. L’ouverture de la bulle relance cette rotation.

- Pneumatiques : type, âge, numéro du stint lorsqu’ils sont connus.
- Dernier tour / stint : dernier tour terminé moins la moyenne des tours précédents terminés du même stint. Signe négatif = plus rapide. Au moins trois tours exploitables sont nécessaires, dont le dernier.
- Gain/perte sur le pilote devant ou derrière : différence moyenne des temps sur les mêmes numéros de tour, appartenant aux stints actuels des deux pilotes. Deux paires de tours au minimum. La fenêtre vaut cinq tours et se règle avec CIRCUIT_PACE_LAP_WINDOW. En dessous de 0,075 s/tour, la page est masquée. Ce sont des différences de rythme, et non une mesure exacte de l’évolution de l’écart sur piste.
- Dernier temps au tour et nombre d’arrêts : page supplémentaire lorsque les données existent.

Les tours d’entrée et de sortie des stands sont exclus des comparaisons de rythme. Les tours incomplets ou futurs le sont aussi. Le script ne prétend pas filtrer les périodes de voiture de sécurité, les tours sous drapeau jaune ou tous les effets du trafic : il faudrait compléter les données et les règles pour cela.

## Pages d’undercut : interface intégrée, moteur à construire

Les pages sont prêtes et restent masquées tant qu’aucune projection étayée n’est disponible. Aucun résultat fictif ou simple extrapolation de l’écart actuel n’est présenté.

Les fenêtres indicatives demandées sont : soft 15–20, medium 25–30, hard 35–40 tours. L’affichage peut commencer deux tours avant le début de la fenêtre, pour le pilote qui envisage de s’arrêter. Il n’est pas activé pour les pneus pluie/intermédiaires.

Le modèle devra comparer les deux stratégies d’arrêt sur un horizon explicite, tenir compte des tours de sortie, de la chauffe, du trafic et du rythme par équipe, et calculer la perte nette par rapport à la trajectoire de course. Les essais libres peuvent alimenter ce modèle, mais ne sont pas encore chargés/calculés dans cette version de l’application. Un calcul serveur est préférable avant d’activer ces pages.

La médiane des passages aux stands de la course est préparée dans le code : rejet des durées supérieures à 110 % de la médiane initiale, puis nouvelle médiane. Ce temps de passage n’est pas la perte nette en course. La documentation OpenF1 distingue lane_duration (pit_duration, son ancien nom) du temps d’immobilisation stop_duration : https://openf1.org/docs/#pit

### Contrat du futur modèle

Le lecteur accepte un fichier facultatif driver_strategy_forecasts.json dans le bundle. Format vide valide :

```json
{"forecasts": []}
```

Chaque élément contient les champs suivants, tous obligatoires :

| Champ | Rôle |
| --- | --- |
| session_key | Session OpenF1 exacte |
| driver_number | Pilote observé |
| neighbour_driver_number | Pilote devant pour attack, derrière pour risk |
| lap_number | Tour actuel du pilote observé |
| kind | attack ou risk |
| predicted_gap_seconds | Écart projeté attaquant moins cible, après le cycle d’arrêts ; positif = encore derrière, négatif = devant |
| computed_at | Date UTC ISO 8601 de production, sans données futures |
| team_name | Équipe du pilote attaquant |
| team_pace_samples | Nombre de tours utilisés pour le rythme de cette équipe |
| pit_samples | Nombre de passages aux stands conservés |
| pit_median_filtered_seconds | Médiane après le rejet à +10 % |
| team_separated | true uniquement si les modèles de rythme sont séparés par équipe |
| calibrated_pit_loss | true uniquement si la perte nette sur piste a été calibrée |

La page exige au moins trois échantillons de rythme et de pitlane, le voisin actuel, le même tour et la même session, une projection produite il y a au maximum 120 secondes de session, et un écart projeté strictement inférieur à deux secondes (ou négatif). Si la médiane de la course est disponible, une incohérence de plus de 10 % avec celle du modèle empêche l’affichage. Sans médiane de course, le modèle pourra fournir celle des essais libres. Les flags du contrat sont des attestations du futur modèle : ils ne remplacent pas sa validation.

Ce fichier est un point d’intégration pour une future étape ; il n’est pas encore récupéré dynamiquement depuis le serveur. Le modèle et son branchement réseau restent à développer lorsque le calcul d’undercut sera précisé.
