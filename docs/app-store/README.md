# Mac App Store distribution

Build from a clean full clone with the [usual tools](../../README.md#build) and Homebrew Ruby 3.2. Run `just bundle-install` once. The [Fastfile](../../fastlane/Fastfile) uses `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_PATH` from the environment or `~/Documents/ifiles/.env.apple` (override with `ENV_FILE`). Keep keys and session files outside Git.

## First launch

1. Publish the matching source and [policy](../../Store/Privacy.txt) on main. Verify the URLs in [metadata](../../fastlane/metadata/en-US/) while signed out. Confirm agreements and trader status as applicable.
2. The team API key cannot create the first app record. Use [App Store Connect → Apps → New App](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/) for macOS, **smolstep**, English (US), bundle ID and SKU `dev.rocry.smolstep` (app ID `6853547968`). This keeps the first binary upload in Fastlane. Use Free and enable every territory except China mainland.
3. Enter the private review contact in App Store Connect before sending metadata, or supply local ignored `first_name.txt`, `last_name.txt`, `phone_number.txt` and `email_address.txt` under `fastlane/metadata/review_information/`. Confirm content rights for a local document viewer. No sign-in is needed.

## Release commands

Run only the operations you intend. Only `store-submit` submits for review. The Developer ID and Homebrew workflow stays on `just release`.

| Command | Effect |
| --- | --- |
| `just store` | Locally archive and export with Xcode automatic signing. Keep the archive, dSYMs and matching source. |
| `just store-check [PKG]` | Offline Fastlane parsing and Mac screenshot checks. With a package, also check installer signature, app identifier and branch version. |
| `just store-validate PKG` | Fastlane verification only. Requires an existing record. |
| `just store-upload PKG` | Upload only the signed build. Check the build number against TestFlight first. |
| `just store-metadata` | Set automatic release after approval, the editable store version, localized fields, category, copyright, age answers, review notes and attachment. Replaces existing review attachments. |
| `just store-screenshots` | Replace both locales’ draft Mac screenshots after metadata. The zh-Hans files link to the same English UI captures. |
| `just store-privacy` | Replace draft answers using an Apple ID session. Review and publish them in App Store Connect. |

Use the package path printed by `just store`, normally `.build/store/<commit-count>/export/SmolStep.pkg`. Fastlane reads the store version from the XcodeGen settings. Check the processed build, draft, privacy publication and availability before running `just store-submit BUILD` with the exact build number. This selects the build and submits it for review with automatic release after approval.

[Deliver](https://docs.fastlane.tools/actions/deliver/) sends the [age questionnaire](../../fastlane/age_rating.json) with the API key. Apple calculates the rating. [App privacy](https://docs.fastlane.tools/actions/upload_app_privacy_details_to_app_store/) requires an Apple ID session (`FASTLANE_USER` or `APPLE_ID`, with normal Fastlane authentication). Its [answers](../../fastlane/app_privacy_details.json) are separate from the policy URL. If session access is unavailable, use App Store Connect → App Privacy. Review the draft before publishing.

The free launch has no purchases. Deliver does not configure subscription products. For the later update, use App Store Connect → Monetization or the API-key-backed `asc subscriptions` commands.
