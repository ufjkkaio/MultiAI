#if os(iOS)
import GoogleMobileAds
import SwiftUI
import UIKit

/// アンカー型バナー。専用 VC を `rootViewController` にして読み込み、成功した高さだけレイアウトに反映する。
struct AdMobBannerView: View {
    @State private var bannerHeight: CGFloat = 0

    var body: some View {
        AdMobBannerControllerRepresentable(
            adUnitID: AdMobConfiguration.bannerAdUnitID,
            bannerHeight: $bannerHeight
        )
        .frame(height: bannerHeight)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(bannerHeight <= 0)
    }
}

private struct AdMobBannerControllerRepresentable: UIViewControllerRepresentable {
    let adUnitID: String
    @Binding var bannerHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(bannerHeightBinding: $bannerHeight)
    }

    func makeUIViewController(context: Context) -> AdMobBannerHostViewController {
        let vc = AdMobBannerHostViewController()
        vc.coordinator = context.coordinator
        vc.adUnitID = adUnitID
        return vc
    }

    func updateUIViewController(_ uiViewController: AdMobBannerHostViewController, context: Context) {
        uiViewController.adUnitID = adUnitID
        uiViewController.coordinator = context.coordinator
        uiViewController.reloadBannerIfNeeded()
    }

    final class Coordinator: NSObject, GADBannerViewDelegate {
        private var bannerHeightBinding: Binding<CGFloat>

        init(bannerHeightBinding: Binding<CGFloat>) {
            self.bannerHeightBinding = bannerHeightBinding
        }

        func bannerViewDidReceiveAd(_ bannerView: GADBannerView) {
            let h = bannerView.adSize.size.height
            Task { @MainActor in
                self.bannerHeightBinding.wrappedValue = h
            }
        }

        func bannerView(_ bannerView: GADBannerView, didFailToReceiveAdWithError error: Error) {
            #if DEBUG
            print("[AdMob] banner failed: \(error.localizedDescription)")
            #endif
            Task { @MainActor in
                self.bannerHeightBinding.wrappedValue = 0
            }
        }
    }
}

private final class AdMobBannerHostViewController: UIViewController {
    var coordinator: AdMobBannerControllerRepresentable.Coordinator?
    var adUnitID: String = ""
    private var bannerView: GADBannerView?
    private var lastLayoutWidth: CGFloat = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reloadBannerIfNeeded()
    }

    override func viewWillTransition(to size: CGSize, with transitionCoordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: transitionCoordinator)
        transitionCoordinator.animate(alongsideTransition: { _ in
            self.lastLayoutWidth = 0
        }, completion: { _ in
            self.reloadBannerIfNeeded(force: true)
        })
    }

    func reloadBannerIfNeeded(force: Bool = false) {
        let w = resolvedBannerWidth()
        if !force, abs(w - lastLayoutWidth) < 1, bannerView != nil {
            return
        }
        lastLayoutWidth = w

        let adSize = GADCurrentOrientationAnchoredAdaptiveBannerAdSizeWithWidth(w)
        if let existing = bannerView {
            existing.adUnitID = adUnitID
            existing.adSize = adSize
            existing.delegate = coordinator
            existing.rootViewController = self
            existing.load(GADRequest())
            return
        }

        let banner = GADBannerView(adSize: adSize)
        banner.adUnitID = adUnitID
        banner.delegate = coordinator
        banner.rootViewController = self
        banner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            banner.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        bannerView = banner
        banner.load(GADRequest())
    }

    /// `UIScreen.main` は非推奨のため、コンテナ幅と `windowScene` を使う。
    private func resolvedBannerWidth() -> CGFloat {
        let bw = view.bounds.width
        if bw > 1 { return bw }
        if let ww = view.window?.bounds.width, ww > 1 { return ww }
        if let scene = view.window?.windowScene {
            let sw = scene.screen.bounds.width
            if sw > 1 { return sw }
        }
        return 320
    }
}

#else

import SwiftUI

struct AdMobBannerView: View {
    var body: some View { EmptyView() }
}

#endif
