import Foundation

/// AdMob の設定。アプリ ID とバナー広告ユニットは別物です。
///
/// - **`GADApplicationIdentifier`（`MultiAI/Info.plist`）**  
///   AdMob の **アプリ ID**（`…~…`）。SDK 初期化専用で、バナー枠 ID とは別です。
///
/// - **`bannerAdUnitID`**  
///   「広告ユニット」で作成した **バナー**の ID（`ca-app-pub-xxxxxxxxxxxxxxxx/zzzzzzzzzz`）。  
///   コード内の `GADBannerView.adUnitID` のみに使います。
///
/// 1. アプリ ID → `MultiAI/Info.plist` の `GADApplicationIdentifier`
/// 2. 本番バナー枠 → `#else` の `bannerAdUnitID`（Debug は Google のテスト枠）
enum AdMobConfiguration {
    #if DEBUG
    static let bannerAdUnitID = "ca-app-pub-3940256099942544/2435281174"
    #else
    static let bannerAdUnitID = "ca-app-pub-1528793719248241/4120576626"
    #endif
}
