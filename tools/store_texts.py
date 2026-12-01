"""The App Store page's texts, in the 30 languages the App Store has, from the Android app's Play
listing (vi-translator-android/fastlane/metadata/android/<locale>/full_description.txt): the same
description, with the iPhone's requirement line in place of Android's and without the "screen off"
line. Writes fastlane/metadata/<App Store locale>/ (fastlane deliver's layout).

    python tools/store_texts.py ../../AndroidStudioProjects/vi-translator-android
"""
import json
import os
import sys

android = sys.argv[1] if len(sys.argv) > 1 else r"C:\Users\fouad\AndroidStudioProjects\vi-translator-android"
src = os.path.join(android, "fastlane", "metadata", "android")
out = os.path.join(os.path.dirname(__file__), "..", "fastlane", "metadata")

NAME = "VI Translator - Live Subtitles"
SUPPORT = "https://vitranslator.app/"
PRIVACY = "https://vitranslator.app/privacy/"

# Play locale -> App Store locale, the iPhone requirement line, the keywords (100 characters at most)
LANGS = {
    "en-US": ("en-US", "• An iPhone or iPad (iOS 16 or newer)",
              "translator,subtitles,translate,PS5,Xbox,remote play,TV,Arabic,live,captions,game,overlay"),
    "ar": ("ar-SA", "• جهاز iPhone أو iPad (بنظام iOS 16 أو أحدث)",
           "مترجم,ترجمة,ترجمة الألعاب,ترجمة فورية,ترجمة عربية,PS5,Xbox,تلفاز,ألعاب,نصوص,بلايستيشن"),
    "bn-BD": ("bn-BD", "• একটি iPhone বা iPad (iOS 16 বা নতুন)",
              "অনুবাদ,সাবটাইটেল,গেম,PS5,Xbox,টিভি,লাইভ,অনুবাদক"),
    "cs-CZ": ("cs", "• iPhone nebo iPad (iOS 16 nebo novější)",
              "překladač,titulky,překlad,PS5,Xbox,remote play,TV,hry,živě"),
    "de-DE": ("de-DE", "• Ein iPhone oder iPad (iOS 16 oder neuer)",
              "Übersetzer,Untertitel,übersetzen,PS5,Xbox,Remote Play,TV,Spiele,live"),
    "el-GR": ("el", "• Ένα iPhone ή iPad (iOS 16 ή νεότερο)",
              "μετάφραση,υπότιτλοι,μεταφραστής,PS5,Xbox,τηλεόραση,παιχνίδια,live"),
    "es-419": ("es-MX", "• Un iPhone o iPad (iOS 16 o posterior)",
               "traductor,subtítulos,traducir,PS5,Xbox,remote play,TV,juegos,en vivo"),
    "es-ES": ("es-ES", "• Un iPhone o iPad (iOS 16 o posterior)",
              "traductor,subtítulos,traducir,PS5,Xbox,remote play,TV,juegos,en directo"),
    "fr-FR": ("fr-FR", "• Un iPhone ou un iPad (iOS 16 ou version ultérieure)",
              "traducteur,sous-titres,traduire,PS5,Xbox,remote play,TV,jeux,direct"),
    "hi-IN": ("hi", "• एक iPhone या iPad (iOS 16 या नया)",
              "अनुवाद,सबटाइटल,अनुवादक,गेम,PS5,Xbox,टीवी,लाइव"),
    "id": ("id", "• iPhone atau iPad (iOS 16 atau lebih baru)",
           "penerjemah,subtitle,terjemahan,PS5,Xbox,remote play,TV,game,langsung"),
    "it-IT": ("it", "• Un iPhone o iPad (iOS 16 o successivo)",
              "traduttore,sottotitoli,tradurre,PS5,Xbox,remote play,TV,giochi,dal vivo"),
    "ja-JP": ("ja", "• iPhone または iPad（iOS 16 以降）",
              "翻訳,字幕,ゲーム,PS5,Xbox,リモートプレイ,テレビ,リアルタイム,翻訳アプリ"),
    "ko-KR": ("ko", "• iPhone 또는 iPad(iOS 16 이상)",
              "번역,자막,번역기,게임,PS5,Xbox,리모트 플레이,TV,실시간"),
    "mr-IN": ("mr-IN", "• iPhone किंवा iPad (iOS 16 किंवा नवीन)",
              "भाषांतर,सबटायटल,गेम,PS5,Xbox,टीव्ही,लाइव्ह"),
    "ms": ("ms", "• iPhone atau iPad (iOS 16 atau lebih baharu)",
           "penterjemah,sari kata,terjemahan,PS5,Xbox,remote play,TV,permainan,langsung"),
    "nl-NL": ("nl-NL", "• Een iPhone of iPad (iOS 16 of nieuwer)",
              "vertaler,ondertiteling,vertalen,PS5,Xbox,remote play,tv,games,live"),
    "pl-PL": ("pl", "• iPhone lub iPad (iOS 16 lub nowszy)",
              "tłumacz,napisy,tłumaczenie,PS5,Xbox,remote play,TV,gry,na żywo"),
    "pt-BR": ("pt-BR", "• Um iPhone ou iPad (iOS 16 ou posterior)",
              "tradutor,legendas,traduzir,PS5,Xbox,remote play,TV,jogos,ao vivo"),
    "ro": ("ro", "• Un iPhone sau iPad (iOS 16 sau mai nou)",
           "traducător,subtitrări,traducere,PS5,Xbox,remote play,TV,jocuri,live"),
    "ru-RU": ("ru", "• iPhone или iPad (iOS 16 или новее)",
              "переводчик,субтитры,перевод,PS5,Xbox,remote play,ТВ,игры,онлайн"),
    "ta-IN": ("ta-IN", "• iPhone அல்லது iPad (iOS 16 அல்லது புதியது)",
              "மொழிபெயர்ப்பு,சப்டைட்டில்,கேம்,PS5,Xbox,டிவி"),
    "te-IN": ("te-IN", "• iPhone లేదా iPad (iOS 16 లేదా కొత్తది)",
              "అనువాదం,సబ్‌టైటిల్స్,గేమ్,PS5,Xbox,టీవీ"),
    "th": ("th", "• iPhone หรือ iPad (iOS 16 ขึ้นไป)",
           "แปลภาษา,ซับไตเติ้ล,เกม,PS5,Xbox,ทีวี,แปลสด"),
    "tr-TR": ("tr", "• Bir iPhone veya iPad (iOS 16 ya da daha yeni)",
              "çevirmen,altyazı,çeviri,PS5,Xbox,remote play,TV,oyun,canlı"),
    "uk": ("uk", "• iPhone або iPad (iOS 16 або новіша)",
           "перекладач,субтитри,переклад,PS5,Xbox,remote play,ТБ,ігри,наживо"),
    "ur": ("ur-PK", "• iPhone یا iPad (iOS 16 یا اس سے نیا)",
           "مترجم,ترجمہ,سب ٹائٹل,گیم,PS5,Xbox,ٹی وی,لائیو"),
    "vi": ("vi", "• iPhone hoặc iPad (iOS 16 trở lên)",
           "dịch,phụ đề,trình dịch,PS5,Xbox,remote play,TV,trò chơi,trực tiếp"),
    "zh-CN": ("zh-Hans", "• iPhone 或 iPad（iOS 16 或更高版本）",
              "翻译,字幕,游戏,PS5,Xbox,远程游玩,电视,实时翻译,翻译器"),
    "zh-TW": ("zh-Hant", "• iPhone 或 iPad（iOS 16 或以上版本）",
              "翻譯,字幕,遊戲,PS5,Xbox,遙控遊玩,電視,即時翻譯,翻譯器"),
}

# The TV line without its brands (App Review, guideline 2.3.10: no Android or other platforms in the
# description): "a smart TV with the VI Translator TV app"
TV_LINES = {
 "ar-SA": "• جهاز PS5 أو Xbox، وتلفاز ذكي عليه تطبيق VI Translator للتلفاز، وكلها على الشبكة المنزلية نفسها",
 "bn-BD": "• একটি PS5 বা Xbox, আর VI Translator টিভি অ্যাপসহ একটি স্মার্ট টিভি, সবই একই হোম নেটওয়ার্কে",
 "cs": "• Konzoli PS5 nebo Xbox a chytrou televizi s aplikací VI Translator pro TV, vše ve stejné domácí síti",
 "de-DE": "• Eine PS5 oder Xbox und einen Smart-TV mit der TV-App VI Translator, alle im selben Heimnetz",
 "el": "• Ένα PS5 ή Xbox και μια έξυπνη τηλεόραση με την εφαρμογή VI Translator για TV, όλα στο ίδιο οικιακό δίκτυο",
 "en-US": "• A PS5 or Xbox, and a smart TV with the VI Translator TV app, all on the same home network",
 "es-ES": "• Una PS5 o Xbox y una smart TV con la app VI Translator para TV, todo en la misma red doméstica",
 "es-MX": "• Una PS5 o Xbox, y una smart TV con la app VI Translator para TV, todo en la misma red de tu casa",
 "fr-FR": "• Une PS5 ou une Xbox, et une smart TV avec l'appli TV VI Translator, le tout sur le même réseau domestique",
 "hi": "• एक PS5 या Xbox, और VI Translator टीवी ऐप वाला स्मार्ट टीवी, सभी उसी होम नेटवर्क पर",
 "id": "• PS5 atau Xbox, dan smart TV dengan aplikasi TV VI Translator, semuanya di jaringan rumah yang sama",
 "it": "• Una PS5 o Xbox e una smart TV con l'app VI Translator per TV, tutte sulla stessa rete di casa",
 "ja": "• PS5またはXbox、そしてVI Translatorテレビアプリを入れたスマートテレビ。すべて同じホームネットワーク内",
 "ko": "• PS5 또는 Xbox, 그리고 VI Translator TV 앱이 설치된 스마트 TV, 모두 같은 홈 네트워크에 연결",
 "mr-IN": "• PS5 किंवा Xbox, आणि VI Translator टीव्ही ॲप असलेला स्मार्ट टीव्ही, सर्व त्याच घरच्या नेटवर्कवर",
 "ms": "• PS5 atau Xbox, dan TV pintar dengan apl TV VI Translator, semuanya pada rangkaian rumah yang sama",
 "nl-NL": "• Een PS5 of Xbox, en een smart-tv met de VI Translator-tv-app, allemaal op hetzelfde thuisnetwerk",
 "pl": "• PS5 lub Xbox oraz smart TV z aplikacją VI Translator na telewizor – wszystko w tej samej sieci domowej",
 "pt-BR": "• Um PS5 ou Xbox e uma smart TV com o app VI Translator para TV, todos na mesma rede doméstica",
 "ro": "• Un PS5 sau un Xbox și un smart TV cu aplicația VI Translator pentru TV, toate în aceeași rețea de acasă",
 "ru": "• PS5 или Xbox и смарт-телевизор с приложением VI Translator для ТВ, всё в одной домашней сети",
 "ta-IN": "• PS5 அல்லது Xbox, மற்றும் VI Translator டிவி ஆப் உள்ள ஸ்மார்ட் டிவி, அனைத்தும் அதே வீட்டு நெட்வொர்க்கில்",
 "te-IN": "• PS5 లేదా Xbox, మరియు VI Translator టీవీ యాప్ ఉన్న స్మార్ట్ టీవీ, అన్నీ అదే ఇంటి నెట్‌వర్క్‌లో",
 "th": "• PS5 หรือ Xbox และสมาร์ททีวีที่มีแอป VI Translator สำหรับทีวี ทั้งหมดอยู่ในเครือข่ายในบ้านเดียวกัน",
 "tr": "• Bir PS5 veya Xbox ve VI Translator TV uygulaması yüklü bir akıllı TV; hepsi aynı ev ağında",
 "uk": "• PS5 або Xbox і смарт-телевізор із застосунком VI Translator для телевізора — усе в тій самій домашній мережі",
 "ur-PK": "• PS5 یا Xbox، اور VI Translator ٹی وی ایپ والا اسمارٹ ٹی وی، سب اسی گھریلو نیٹ ورک پر",
 "vi": "• PS5 hoặc Xbox, và smart TV có ứng dụng VI Translator cho TV, tất cả cùng mạng gia đình",
 "zh-Hans": "• PS5 或 Xbox，以及安装了 VI Translator 电视应用的智能电视，且都处于同一家庭网络",
 "zh-Hant": "• PS5 或 Xbox，以及安裝了 VI Translator 電視應用程式的智慧電視，且全部位於同一個家用網路"
}

CONSOLE = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "store_console_lines.json"), encoding="utf-8"))

for play, (apple, requirement, keywords) in LANGS.items():
    assert len(keywords) <= 100, (play, len(keywords))
    lines = open(os.path.join(src, play, "full_description.txt"), encoding="utf-8").read().rstrip("\n").split("\n")
    assert len(lines) == 21, (play, len(lines))
    # line 9: "works with the phone's screen off (PS5)"; line 13: the Android requirement
    assert lines[8].startswith("•") and lines[12].startswith("•"), play
    lines[12] = requirement
    del lines[8]
    # (the TV line, now line 13: its brands out)
    assert "TV" in lines[12] or "টিভি" in lines[12] or "टीव्ही" in lines[12], (play, lines[12])
    lines[12] = TV_LINES[apple]
    # (no console named: "a gaming console", one bullet for linking it, a disclaimer naming no company —
    # tools/store_console_lines.json, by line number; the Xbox bullet, line 6, goes)
    for n, line in CONSOLE[apple].items():
        if n.isdigit():
            lines[int(n) - 1] = line
    del lines[5]
    keywords = CONSOLE[apple]["keywords"]
    text = "\n".join(lines) + "\n"
    assert len(text) <= 4000
    d = os.path.join(out, apple)
    os.makedirs(d, exist_ok=True)
    files = {"name.txt": NAME, "description.txt": text, "keywords.txt": keywords,
             "support_url.txt": SUPPORT, "privacy_url.txt": PRIVACY, "marketing_url.txt": SUPPORT}
    for f, v in files.items():
        open(os.path.join(d, f), "w", encoding="utf-8", newline="\n").write(v.rstrip("\n") + "\n")
print(len(LANGS), "languages written to", os.path.normpath(out))
