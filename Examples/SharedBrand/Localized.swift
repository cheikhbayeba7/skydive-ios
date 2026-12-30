import Foundation

/// Traduit un texte fixe au moment de l'affichage. Les états internes, les
/// rapports et les messages réseau restent en anglais ; un texte inconnu
/// (réponse de l'assistant, erreur système) est renvoyé tel quel.
func tr(_ key: String) -> String {
    guard !key.isEmpty else { return key }
    let found = Bundle.main.localizedString(forKey:key,value:nil,table:nil)
    guard found == key, let digits = key.range(of:"[0-9]+",options:.regularExpression) else { return found }
    // Messages contenant un code variable, par exemple « (HTTP 403) ».
    let template = key.replacingCharacters(in:digits,with:"%@")
    let translated = Bundle.main.localizedString(forKey:template,value:nil,table:nil)
    return translated == template ? key : translated.replacingOccurrences(of:"%@",with:key[digits])
}
