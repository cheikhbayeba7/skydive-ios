# Install the IPA / Installer l’IPA

[English](#english) · [Français](#français)

## English

`Skydive-unsigned.ipa` is the compiled app **without a signature**. An iPhone won’t
install it as is: you sign it with your own Apple account, which can be free.

### Before you start

- An iPhone running **iOS 27**, with **Developer Mode** turned on.
- Apple’s developer services prepared on the iPhone. The tested way is to connect it
  once to a Mac with **Xcode 27**. Other ways haven’t been tested with this version.
- The [WireGuard app](https://apps.apple.com/app/wireguard/id1441195209).
- A ChatGPT account with Skydive access.

### Install

1. Download `Skydive-unsigned.ipa` and `SHA256SUMS` from the
   [Releases page](https://github.com/cheikhbayeba7/skydive-ios/releases).
2. Check the file: `shasum -a 256 -c SHA256SUMS`
3. Open it in a signing tool such as [Sideloadly](https://sideloadly.io/) and sign it
   with your Apple account. **Keep the app extension**: it shows the Confirm and
   Cancel buttons. These tools are made by other people. Use one you trust.
4. On the iPhone, trust your certificate in **Settings → General → VPN & Device
   Management**.
5. [Set up WireGuard](wireguard.md), then pair the iPhone in Skydive.

With a free account, the signature expires after seven days. Sign and install again
with the same account and app identifier to keep your data.

## Français

`Skydive-unsigned.ipa` est l’app compilée **sans signature**. L’iPhone ne l’installe
pas telle quelle : vous la signez avec votre propre compte Apple, même gratuit.

### Avant de commencer

- Un iPhone sous **iOS 27**, avec le **mode développeur** activé.
- Les services de développement Apple préparés sur l’iPhone. La méthode testée consiste
  à le brancher une fois à un Mac avec **Xcode 27**. Les autres n’ont pas été testées
  avec cette version.
- L’app [WireGuard](https://apps.apple.com/app/wireguard/id1441195209).
- Un compte ChatGPT qui a accès à Skydive.

### Installer

1. Téléchargez `Skydive-unsigned.ipa` et `SHA256SUMS` depuis la
   [page des versions](https://github.com/cheikhbayeba7/skydive-ios/releases).
2. Vérifiez le fichier : `shasum -a 256 -c SHA256SUMS`
3. Ouvrez-le dans un outil de signature comme [Sideloadly](https://sideloadly.io/) et
   signez-le avec votre compte Apple. **Gardez l’extension de l’app** : elle affiche les
   boutons Confirmer et Annuler. Ces outils sont faits par d’autres personnes. Prenez-en
   un en qui vous avez confiance.
4. Sur l’iPhone, approuvez votre certificat dans **Réglages → Général → VPN et gestion
   de l’appareil**.
5. [Configurez WireGuard](wireguard.md), puis jumelez l’iPhone dans Skydive.

Avec un compte gratuit, la signature expire au bout de sept jours. Signez et installez de
nouveau avec le même compte et le même identifiant d’app pour garder vos données.
