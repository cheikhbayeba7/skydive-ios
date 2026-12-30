<div align="center">
  <img src="Docs/Brand/skydive.webp" width="100%" alt="Skydive pour iOS : pilotez votre iPhone à la voix ou par écrit">
  <br><br>
  <strong>Parlez ou écrivez. Votre iPhone fait le reste.</strong>
  <br><br>
  <a href="README.md">🇬🇧 English</a> &nbsp; · &nbsp;
  <a href="https://github.com/cheikhbayeba7/skydive-ios/releases">Télécharger</a> &nbsp; · &nbsp;
  <a href="#compiler">Compiler</a> &nbsp; · &nbsp;
  <a href="#première-session">Première session</a> &nbsp; · &nbsp;
  <a href="#vie-privée-et-sécurité">Vie privée</a> &nbsp; · &nbsp;
  <a href="#questions-fréquentes">Questions</a>
</div>

<br>

> **« Ouvre Spotify et va dans ma bibliothèque. »**<br>
> **« Écris une note avec la liste de courses de demain. »**<br>
> **« Envoie-moi un message : appeler la banque à 9 h. »** Vous touchez **Confirmer** avant l’envoi.

Skydive voit l’écran de votre iPhone, puis touche, fait défiler et écrit dans vos apps pour faire ce que vous demandez. Une fois l’app installée et jumelée, le Mac n’est plus nécessaire.

Cette version part de [JuanQuenga/skydive-ios](https://github.com/JuanQuenga/skydive-ios). Elle **fonctionne avec un compte Apple gratuit**, se souvient des sessions passées et demande votre accord avant d’envoyer un message.

> [!NOTE]
> **Projet non officiel et expérimental**, sans lien avec OpenAI ni Apple. Il faut un compte ChatGPT qui a accès à Skydive, et OpenAI peut changer le service à tout moment. Consultez [la page d’OpenAI](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) pour les forfaits et les pays acceptés.

## Ce que cette version ajoute

| | |
|---|---|
| **Compte Apple gratuit** | L’app WireGuard remplace une extension VPN réservée aux comptes développeur payants. [Le guide](Docs/wireguard.md) |
| **Écrit ou voix** | Écrivez vos demandes pendant une session et coupez le micro quand vous ne pouvez pas parler. |
| **Mémoire** | Garde 30 jours de souvenirs sur l’iPhone, séparés par compte ChatGPT et effaçables à tout moment. |
| **Connaît votre téléphone** | Sait quelles apps sont installées et suit vos instructions personnelles. Le partage des noms d’apps peut être coupé. |
| **Votre accord avant l’envoi** | **Confirmer** et **Annuler** s’affichent dans l’île dynamique. Sans réponse, rien n’est confirmé. |
| **Tous les textes** | Écrit les accents, les emojis, les autres alphabets et les longs textes. |
| **Quota visible** | Montre le temps Skydive qu’il vous reste. |
| **Interface en français** | Suit la langue de l’iPhone. |

## Voir ce qu’il vous reste

<img src="Docs/Brand/usage-fr.webp" width="300" align="right" alt="Écran d’utilisation avec des données d’exemple : 75 % de l’essai Skydive restants, environ 45 minutes sur 60">

Ouvrez **Réglages → Utilisation et historique**. Les barres partent de 100 % et descendent vers 0 %, comme chez OpenAI. Elles passent à l’orange à 25 % et au rouge à 10 %.

- **Essai avec Plus :** pourcentage restant, avec une estimation des minutes restantes et utilisées sur 60.
- **Forfaits au quota commun, comme Pro :** pourcentage seul. OpenAI ne donne pas de minutes pour ces forfaits, donc l’app n’en invente pas.
- **ChatGPT et Codex :** affichés à part quand leur quota est différent de celui de Skydive.

La capture contient des données d’exemple. L’affichage Pro suit la documentation d’OpenAI, mais n’a pas été vérifié avec un vrai compte Pro.

<br clear="right">

## Installer l’IPA

Téléchargez l’app non signée sur [la page des versions](https://github.com/cheikhbayeba7/skydive-ios/releases), puis signez-la avec votre compte Apple, même gratuit. Suivez [le guide d’installation](Docs/install-ipa.md#français).

## Compiler

Il vous faut un iPhone sous iOS 27 avec le mode développeur activé, un Mac avec Xcode 27 et un compte Apple, même gratuit. Installez aussi Git, Python 3, XcodeGen, ripgrep et Rust avec rustup.

```sh
git clone https://github.com/cheikhbayeba7/skydive-ios.git
cd skydive-ios
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Dans `Config/Local.xcconfig`, mettez un identifiant d’app unique et votre équipe Apple :

```xcconfig
PROBE_BUNDLE_ID = com.exemple.skydive
PROBE_TEAM = VOTRE_EQUIPE
```

```sh
bash Scripts/build-macos.sh
open CellUseDemo.xcodeproj
```

Dans Xcode, choisissez le schéma **CellUseDemo** et votre iPhone, puis **Product → Run**.

## Première session

1. **Connectez ChatGPT** sur la page d’OpenAI.
2. **Activez le tunnel Skydive** dans WireGuard en suivant [le guide](Docs/wireguard.md).
3. **Jumelez l’iPhone** dans **Réglages → Contrôle de l’iPhone**. Gardez le code à six chiffres pour vous.
4. **Démarrez une session**, puis dites ou écrivez : « Ouvre Calculatrice et touche sept. »

Mettez la session en pause ou arrêtez-la depuis l’app à tout moment.

## Vie privée et sécurité

- **Pendant une session, l’écran et le micro sont envoyés à OpenAI**, notifications visibles comprises. Coupez le micro si vous préférez écrire.
- **La mémoire et les noms d’apps** sont aussi envoyés, sauf si vous les désactivez dans **Réglages → Mémoire et préférences**. La mémoire peut contenir du texte vu à l’écran ou dicté.
- **L’accord avant l’envoi dépend de l’assistant.** S’il ne le demande pas, l’app ne reconnaît pas seule un bouton « Envoyer ». Commencez par des messages sans importance.
- **Surveillez les actions.** Évitez les achats, les mots de passe et les suppressions.

## Questions fréquentes

**Faut-il un Mac ?** Oui pour compiler. Avec l’IPA, il suffit d’un outil de signature, mais la préparation de l’iPhone n’a été testée qu’avec un Mac et Xcode. L’ordinateur n’est plus nécessaire ensuite.

**Un compte Apple gratuit suffit-il ?** Oui. La signature gratuite expire au bout de sept jours : il faut alors réinstaller l’app.

**Quel iPhone ?** Un iPhone sous iOS 27. Cette version a été testée sur un iPhone 14 Pro.

**Puis-je garder un autre VPN ?** Pas en même temps. iOS n’en garde qu’un actif.

**Existe-t-il une app prête à installer ?** Il existe un [IPA non signé](Docs/install-ipa.md#français), à signer vous-même. L’app n’est pas sur l’App Store.

## Contribuer

Les corrections, les traductions et les essais sur d’autres iPhone et forfaits sont bienvenus. [Ouvrez une Issue](https://github.com/cheikhbayeba7/skydive-ios/issues/new/choose) pour un bug, une idée ou une question, ou envoyez une pull request. Lisez d’abord [CONTRIBUTING.md](CONTRIBUTING.md), et ne partagez jamais de fichiers de jumelage ou de signature, ni de captures privées.

Si Skydive vous est utile, une ⭐ aide d’autres personnes à le trouver.

Les détails techniques et les crédits sont dans le [README anglais](README.md#inside-the-app). Le code est sous licence [Apache 2.0](LICENSE). Les visuels de Skydive appartiennent à leurs propriétaires : voir les [mentions](THIRD_PARTY_NOTICES.md).
