# SmolStep on the Mac App Store

## Build and check

Use a clean full clone with the [usual build tools](../../README.md#build). Run `just store` on the team Mac. Xcode can manage signing assets using a signed-in account or the release environment (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH` in the environment or `$ENV_FILE`, default `~/Documents/ifiles/.env.apple`). Automatic provisioning can register the bundle ID and create profiles. The export destination is local.

The archive and dSYMs are under `.build/store/<commit-count>/SmolStep.xcarchive`. The package is in the adjacent `export/SmolStep.pkg`. The recipe checks the installer and app signatures and the bundled licences, relink instructions and privacy files. Keep the matching source public for relinking. The [store overlay](../../store.yml) leaves `just release` and the cask workflow alone.

Once an app record exists, run `just store-validate PATH_TO_PKG` with the team API key (standard AuthKey filename). This runs Apple's validation only. An absent record blocks altool with error 19. Successful signing alone cannot establish store acceptance.

## Owner checklist for the free launch

1. Publish the matching sources and [bilingual policy](../../Store/Privacy.txt) on main. Check both public links below while signed out. Confirm current agreements and trader status where applicable.
2. Create the macOS record with name **SmolStep**, bundle ID `dev.rocry.smolstep`, primary language English (US), proposed SKU `smolstep-mac`. Choose **Free**, Graphics & Design, version **0.2.0**, copyright **2026 RoCry**. Choose territories and release timing.
3. Validate the signed package, then upload it via Transporter and select the processed build. Complete the fields below, add the review contact's name, phone and email privately, and submit when ready.

## Listing

Use [English (US)](en-US.md) and [Simplified Chinese](zh-Hans.md). Use the same [three screenshots](screenshots/) in filename order for both. These are real AppKit and Metal windows captured with ScreenCaptureKit at 1440 × 900 points on a Retina display. Each opaque PNG is 2880 × 1800, one of [Apple's accepted sizes](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/). The UI is English. The icon comes from the app bundle.

| Field | Answer |
| --- | --- |
| Support URL | https://github.com/rocrp/smolstep/issues |
| Privacy Policy URL | https://github.com/rocrp/smolstep/blob/main/Store/Privacy.txt |
| [App privacy](https://developer.apple.com/app-store/app-privacy-details/) | No data collected by the app or third parties. No tracking, no linked data, no tracking domains. Leave optional privacy choices URL blank. |
| Age questionnaire | General audience. No restricted content, ads, messaging, user publishing, web browsing, gambling, health or parental controls. No age override or Kids category. Let Apple calculate the rating. |
| Content rights | Local document viewer. No third-party content service. Screenshots use an original keypad model. |
| Export compliance | No non-exempt encryption. CryptoKit SHA-256 makes local cache and settings keys. |
| App Review | No sign-in, account, payment, hardware accessory or configuration required. Attach [Keypad.zip](Keypad.zip). |

The app and Quick Look use sandboxed local storage. Model geometry, names, file hashes and view state stay on the Mac. The Core framework declares file metadata access for user-selected documents. The policy is available offline via Help → Privacy Policy.

## Review notes to paste

Unzip the attached Keypad.zip and open Keypad.step via File → Open. The file dialog at launch is intentional. Drag the Explode slider or press Command-E, select a part in the sidebar and enable X-ray other parts. To inspect a cross section, enable Section Plane and move its slider. To test the Quick Look extension, open the app once, then select Keypad.step in Finder and press Space. The viewer is read-only and works offline.
