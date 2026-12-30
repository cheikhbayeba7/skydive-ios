# Connecter Skydive avec WireGuard

L’extension VPN intégrée d’origine demande la capacité Network Extensions, que les
comptes Apple gratuits ne peuvent pas signer. Cette version ne l’inclut pas. L’app
[WireGuard](https://apps.apple.com/app/wireguard/id1441195209) fournit le VPN, et
Skydive héberge son seul correspondant : un relais limité à `127.0.0.1:51820`.

## Compiler

Suivez [Build for iPhone](../README.md#build-for-iphone) avec votre équipe personnelle
dans `Config/Local.xcconfig`. Ce fichier est ignoré par Git. Une app signée par un
compte gratuit expire au bout de sept jours.

## Connecter

1. Dans Skydive, ouvrez **Réglages → Contrôle de l’iPhone** et touchez **Exporter vers
   WireGuard**. Si WireGuard n’est pas proposé, enregistrez le fichier, puis importez-le
   depuis WireGuard.
2. Activez le tunnel Skydive dans WireGuard. Il remplace tout autre VPN actif.
3. Revenez dans Skydive et continuez le jumelage.

Le fichier contient une clé privée créée sur le téléphone. Ne le partagez pas et
supprimez toute copie après l’import. Il route seulement `10.7.0.1/32`. WireGuard peut
afficher le tunnel comme actif quand Skydive est fermé, mais rien n’y passe.

## Relais

`WireGuardRelay`, dans `CellUseTunnel`, réalise la partie réponse du protocole avec
CryptoKit et BLAKE2s. Il accepte un seul correspondant connu, refuse les paquets rejoués,
renvoie les paquets TCP et UDP des adresses prévues et ignore le reste.
