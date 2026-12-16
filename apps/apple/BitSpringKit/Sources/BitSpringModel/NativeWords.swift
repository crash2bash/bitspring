import Foundation

// The strings only the native apps have, in every language the app has (``nativeStrings`` keeps
// the older ones in English): the Network section's own (the rest of its words are the shared
// dictionaries' `net.*`). A key found in the language's own dictionary wins over these, so a key
// moved there needs no change here beyond deleting its lines. Each language's table is
// "key = value", a line each.

/// The native words, by language code, then by key.
let nativeWords: [String: [String: String]] = nativeWordTables.mapValues { table in
    var words: [String: String] = [:]
    for line in table.split(separator: "\n") {
        guard let eq = line.range(of: " = ") else { continue }
        words[String(line[..<eq.lowerBound]).trimmingCharacters(in: .whitespaces)] = String(line[eq.upperBound...])
    }
    return words
}

private let nativeWordTables: [String: String] = [
    "en": #"""
        native.netIntro = Media servers and computers with shared folders on this network. Their music plays from where it is: nothing is added to the library.
        native.netDlnaIos = The iPhone can't look for media servers (DLNA) yet: only computers with shared folders are found.
        native.netDlnaStore = This version of BitSpring doesn't look for media servers (DLNA): only computers with shared folders are found.
        """#,
    "de": #"""
        native.netIntro = Medienserver und Computer mit freigegebenen Ordnern in diesem Netzwerk. Ihre Musik wird dort abgespielt, wo sie liegt: Nichts wird zur Mediathek hinzugefügt.
        native.netDlnaIos = Nach Medienservern (DLNA) kann das iPhone noch nicht suchen: Gefunden werden nur Computer mit freigegebenen Ordnern.
        native.netDlnaStore = Diese Version von BitSpring sucht nicht nach Medienservern (DLNA): Gefunden werden nur Computer mit freigegebenen Ordnern.
        """#,
    "fr": #"""
        native.netIntro = Les serveurs multimédias et les ordinateurs avec des dossiers partagés de ce réseau. Leur musique est lue là où elle se trouve : rien n’est ajouté à la bibliothèque.
        native.netDlnaIos = L’iPhone ne peut pas encore rechercher les serveurs multimédias (DLNA) : seuls les ordinateurs avec des dossiers partagés sont trouvés.
        native.netDlnaStore = Cette version de BitSpring ne recherche pas les serveurs multimédias (DLNA) : seuls les ordinateurs avec des dossiers partagés sont trouvés.
        """#,
    "es": #"""
        native.netIntro = Servidores multimedia y ordenadores con carpetas compartidas en esta red. Su música se reproduce desde donde está: no se añade nada a la biblioteca.
        native.netDlnaIos = El iPhone aún no puede buscar servidores multimedia (DLNA): solo encuentra ordenadores con carpetas compartidas.
        native.netDlnaStore = Esta versión de BitSpring no busca servidores multimedia (DLNA): solo encuentra ordenadores con carpetas compartidas.
        """#,
    "it": #"""
        native.netIntro = Server multimediali e computer con cartelle condivise su questa rete. La loro musica viene riprodotta da dove si trova: nulla viene aggiunto alla libreria.
        native.netDlnaIos = L’iPhone non può ancora cercare i server multimediali (DLNA): trova solo i computer con cartelle condivise.
        native.netDlnaStore = Questa versione di BitSpring non cerca i server multimediali (DLNA): trova solo i computer con cartelle condivise.
        """#,
    "pt-br": #"""
        native.netIntro = Servidores de mídia e computadores com pastas compartilhadas nesta rede. A música deles toca de onde está: nada é adicionado à biblioteca.
        native.netDlnaIos = O iPhone ainda não consegue procurar servidores de mídia (DLNA): só encontra computadores com pastas compartilhadas.
        native.netDlnaStore = Esta versão do BitSpring não procura servidores de mídia (DLNA): só encontra computadores com pastas compartilhadas.
        """#,
    "nl": #"""
        native.netIntro = Mediaservers en computers met gedeelde mappen op dit netwerk. Hun muziek speelt waar ze staat: er wordt niets aan de bibliotheek toegevoegd.
        native.netDlnaIos = De iPhone kan nog niet naar mediaservers (DLNA) zoeken: alleen computers met gedeelde mappen worden gevonden.
        native.netDlnaStore = Deze versie van BitSpring zoekt niet naar mediaservers (DLNA): alleen computers met gedeelde mappen worden gevonden.
        """#,
    "sv": #"""
        native.netIntro = Mediaservrar och datorer med delade mappar i det här nätverket. Musiken spelas där den ligger: inget läggs till i biblioteket.
        native.netDlnaIos = iPhone kan inte leta efter mediaservrar (DLNA) än: bara datorer med delade mappar hittas.
        native.netDlnaStore = Den här versionen av BitSpring letar inte efter mediaservrar (DLNA): bara datorer med delade mappar hittas.
        """#,
    "da": #"""
        native.netIntro = Medieservere og computere med delte mapper på dette netværk. Musikken afspilles, hvor den ligger: intet føjes til biblioteket.
        native.netDlnaIos = iPhone kan endnu ikke lede efter medieservere (DLNA): kun computere med delte mapper bliver fundet.
        native.netDlnaStore = Denne version af BitSpring leder ikke efter medieservere (DLNA): kun computere med delte mapper bliver fundet.
        """#,
    "nb": #"""
        native.netIntro = Medieservere og datamaskiner med delte mapper på dette nettverket. Musikken spilles der den ligger: ingenting legges til i biblioteket.
        native.netDlnaIos = iPhone kan ikke se etter medieservere (DLNA) ennå: bare datamaskiner med delte mapper blir funnet.
        native.netDlnaStore = Denne versjonen av BitSpring ser ikke etter medieservere (DLNA): bare datamaskiner med delte mapper blir funnet.
        """#,
    "fi": #"""
        native.netIntro = Tämän verkon mediapalvelimet ja tietokoneet, joilla on jaettuja kansioita. Niiden musiikki soi sieltä, missä se on: kirjastoon ei lisätä mitään.
        native.netDlnaIos = iPhone ei vielä osaa etsiä mediapalvelimia (DLNA): vain tietokoneet, joilla on jaettuja kansioita, löytyvät.
        native.netDlnaStore = Tämä BitSpringin versio ei etsi mediapalvelimia (DLNA): vain tietokoneet, joilla on jaettuja kansioita, löytyvät.
        """#,
    "pl": #"""
        native.netIntro = Serwery multimediów i komputery z udostępnionymi folderami w tej sieci. Ich muzyka gra z miejsca, w którym się znajduje: nic nie jest dodawane do biblioteki.
        native.netDlnaIos = iPhone nie potrafi jeszcze szukać serwerów multimediów (DLNA): znajduje tylko komputery z udostępnionymi folderami.
        native.netDlnaStore = Ta wersja BitSpring nie szuka serwerów multimediów (DLNA): znajduje tylko komputery z udostępnionymi folderami.
        """#,
    "cs": #"""
        native.netIntro = Mediální servery a počítače se sdílenými složkami v této síti. Jejich hudba hraje z místa, kde je uložená: do knihovny se nic nepřidává.
        native.netDlnaIos = iPhone zatím neumí hledat mediální servery (DLNA): najde jen počítače se sdílenými složkami.
        native.netDlnaStore = Tato verze BitSpringu nehledá mediální servery (DLNA): najde jen počítače se sdílenými složkami.
        """#,
    "hu": #"""
        native.netIntro = Médiaszerverek és megosztott mappákkal rendelkező számítógépek ezen a hálózaton. A zenéjük ott szól, ahol van: semmi sem kerül a könyvtárba.
        native.netDlnaIos = Az iPhone még nem tud médiaszervereket (DLNA) keresni: csak a megosztott mappákkal rendelkező számítógépeket találja meg.
        native.netDlnaStore = A BitSpring ezen verziója nem keres médiaszervereket (DLNA): csak a megosztott mappákkal rendelkező számítógépeket találja meg.
        """#,
    "ro": #"""
        native.netIntro = Servere media și computere cu dosare partajate din această rețea. Muzica lor se redă de acolo de unde se află: nimic nu se adaugă în bibliotecă.
        native.netDlnaIos = iPhone nu poate căuta încă servere media (DLNA): găsește doar computere cu dosare partajate.
        native.netDlnaStore = Această versiune BitSpring nu caută servere media (DLNA): găsește doar computere cu dosare partajate.
        """#,
    "el": #"""
        native.netIntro = Διακομιστές πολυμέσων και υπολογιστές με κοινόχρηστους φακέλους σε αυτό το δίκτυο. Η μουσική τους παίζει από εκεί όπου βρίσκεται: τίποτα δεν προστίθεται στη βιβλιοθήκη.
        native.netDlnaIos = Το iPhone δεν μπορεί ακόμη να αναζητήσει διακομιστές πολυμέσων (DLNA): βρίσκει μόνο υπολογιστές με κοινόχρηστους φακέλους.
        native.netDlnaStore = Αυτή η έκδοση του BitSpring δεν αναζητά διακομιστές πολυμέσων (DLNA): βρίσκει μόνο υπολογιστές με κοινόχρηστους φακέλους.
        """#,
    "tr": #"""
        native.netIntro = Bu ağdaki medya sunucuları ve paylaşılan klasörleri olan bilgisayarlar. Müzikleri bulundukları yerden çalınır: kitaplığa hiçbir şey eklenmez.
        native.netDlnaIos = iPhone henüz medya sunucularını (DLNA) arayamıyor: yalnızca paylaşılan klasörleri olan bilgisayarlar bulunur.
        native.netDlnaStore = BitSpring'in bu sürümü medya sunucularını (DLNA) aramaz: yalnızca paylaşılan klasörleri olan bilgisayarlar bulunur.
        """#,
    "uk": #"""
        native.netIntro = Медіасервери й комп'ютери зі спільними теками в цій мережі. Їхня музика грає звідти, де лежить: до медіатеки нічого не додається.
        native.netDlnaIos = iPhone поки що не вміє шукати медіасервери (DLNA): знаходяться лише комп'ютери зі спільними теками.
        native.netDlnaStore = Ця версія BitSpring не шукає медіасервери (DLNA): знаходяться лише комп'ютери зі спільними теками.
        """#,
    "ru": #"""
        native.netIntro = Медиасерверы и компьютеры с общими папками в этой сети. Их музыка играет оттуда, где лежит: в медиатеку ничего не добавляется.
        native.netDlnaIos = iPhone пока не умеет искать медиасерверы (DLNA): находятся только компьютеры с общими папками.
        native.netDlnaStore = Эта версия BitSpring не ищет медиасерверы (DLNA): находятся только компьютеры с общими папками.
        """#,
    "ar": #"""
        native.netIntro = خوادم الوسائط والحواسيب ذات المجلدات المشتركة على هذه الشبكة. تُشغَّل موسيقاها من مكانها: لا يُضاف شيء إلى المكتبة.
        native.netDlnaIos = لا يستطيع iPhone البحث عن خوادم الوسائط (DLNA) بعد: يعثر فقط على الحواسيب ذات المجلدات المشتركة.
        native.netDlnaStore = لا يبحث هذا الإصدار من BitSpring عن خوادم الوسائط (DLNA): يعثر فقط على الحواسيب ذات المجلدات المشتركة.
        """#,
    "zh-hans": #"""
        native.netIntro = 此网络上的媒体服务器和带共享文件夹的电脑。音乐在原处播放：不会添加到资料库。
        native.netDlnaIos = iPhone 暂时无法查找媒体服务器（DLNA）：只能找到带共享文件夹的电脑。
        native.netDlnaStore = 此版本的 BitSpring 不查找媒体服务器（DLNA）：只能找到带共享文件夹的电脑。
        """#,
    "zh-hant": #"""
        native.netIntro = 此網路上的媒體伺服器和具有共享資料夾的電腦。音樂從原處播放：不會加入資料庫。
        native.netDlnaIos = iPhone 暫時無法尋找媒體伺服器（DLNA）：只會找到具有共享資料夾的電腦。
        native.netDlnaStore = 此版本的 BitSpring 不會尋找媒體伺服器（DLNA）：只會找到具有共享資料夾的電腦。
        """#,
    "ja": #"""
        native.netIntro = このネットワーク上のメディアサーバと、共有フォルダのあるコンピュータです。音楽はその場所から再生され、ライブラリには何も追加されません。
        native.netDlnaIos = iPhoneはまだメディアサーバ（DLNA）を探せません。見つかるのは共有フォルダのあるコンピュータだけです。
        native.netDlnaStore = このバージョンのBitSpringはメディアサーバ（DLNA）を探しません。見つかるのは共有フォルダのあるコンピュータだけです。
        """#,
    "ko": #"""
        native.netIntro = 이 네트워크의 미디어 서버와 공유 폴더가 있는 컴퓨터입니다. 음악은 있는 곳에서 바로 재생되며, 보관함에는 아무것도 추가되지 않습니다.
        native.netDlnaIos = iPhone에서는 아직 미디어 서버(DLNA)를 찾을 수 없습니다. 공유 폴더가 있는 컴퓨터만 찾습니다.
        native.netDlnaStore = 이 버전의 BitSpring은 미디어 서버(DLNA)를 찾지 않습니다. 공유 폴더가 있는 컴퓨터만 찾습니다.
        """#,
]
