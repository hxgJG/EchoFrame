import Foundation

@main
struct MetadataRepairChecks {
  static func main() {
    let original: [String: Any] = [
      "id": "test", "path": "/Music/黄凯芹 - 晚秋.mp3",
      "title": "ÍíÇï", "artist": "»Æ¿­ÇÛ", "album": "±¦Àö½ð", "playCount": 7
    ]
    let repaired = LumioMetadataRepair.record(original)
    precondition(repaired["title"] as? String == "晚秋")
    precondition(repaired["artist"] as? String == "黄凯芹")
    precondition(repaired["album"] as? String == "宝丽金")
    precondition(repaired["playCount"] as? Int == 7)
    precondition(NSDictionary(dictionary: repaired).isEqual(to: LumioMetadataRepair.record(repaired)))
    for title in ["Café", "Beyoncé", "Voilà déjà", "Mötley Crüe", "晚秋", "hello", "😀", "ÿÿÿÿ"] {
      let item: [String: Any] = ["path": "/Music/晚秋.mp3", "title": title]
      precondition(LumioMetadataRepair.record(item)["title"] as? String == title)
    }
    var unknown = original
    unknown["path"] = "/Music/track01.mp3"
    precondition(LumioMetadataRepair.record(unknown)["title"] as? String == "ÍíÇï")
    let restored = LumioMetadataRepair.library(["audioItems": [original], "themeMode": "dark"])
    precondition((restored["audioItems"] as? [[String: Any]])?.first?["title"] as? String == "晚秋")
    precondition(restored["themeMode"] as? String == "dark")
    let track = ["path": "/Music/Seasons In The Sun.mp3", "title": "Seasons In The Sun",
                 "artist": "WestLife", "album": "ÊÀ½çÉÏ×î¶¯ÌýµÄ¸è³¬¼¶Ììô¥ÏµÁÐºÏ¼¯ ÉÏ"]
    let fixed = LumioMetadataRepair.record(track)
    precondition(fixed["album"] as? String == "世界上最动听的歌超级天籁系列合集 上")
    precondition(fixed["artist"] as? String == track["artist"] && fixed["title"] as? String == track["title"])
    print("Metadata repair checks passed")
  }
}
