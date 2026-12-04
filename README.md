# CarDeck: build and install (iPhone 7, iOS 15.8.8)

## What you need
- The Spotify app installed and signed in on the iPhone (free is fine). It plays the audio; CarDeck controls it.
- A Pocket Casts account with an email and password. CarDeck plays podcasts itself.

## 1. Build the IPA
This download is source code. An IPA can only be compiled with Apple's tools.

### No Mac (free GitHub account)
1. Unzip CarDeck-source.zip on a computer.
2. On github.com create a new repository (public repos build for free; the code holds no passwords).
3. "uploading an existing file": drag in `src`, `www`, `Info.plist`, `entitlements.plist`, `build.sh`, `README.md`. Commit.
4. The `.github` folder is hidden on many computers, so add it by hand: Add file > Create new file,
   name it `.github/workflows/build.yml`, paste the contents of that file, commit.
   (Show hidden files with Cmd+Shift+. on Mac, or View > Show > Hidden items on Windows.)
5. Open the Actions tab > Build CarDeck IPA. If it hasn't started, press Run workflow.
6. When it turns green, download the `CarDeck` artifact and unzip it to get `CarDeck.ipa`.
If it turns red, open the failed step and send me the error text.

### With a Mac
Install Xcode, then in the CarDeck folder run: `bash build.sh`

## 2. Install on the iPhone
### TrollStore (best: never expires)
1. If you don't have TrollStore: on 15.8.7 to 15.8.8 it is installed with TrollRestore.
   Follow https://ios.cfw.guide/installing-dopamine-trollstore/
2. Get CarDeck.ipa onto the phone (AirDrop, iCloud Drive, or download it in Safari).
3. In Files, tap the IPA > Share > TrollStore > Install.

### Alternative: AppSync Unified
1. In Sileo add the source https://cydia.akemi.ai/ and install AppSync Unified and Filza.
2. Open CarDeck.ipa in Filza and tap Install.
Sideloadly or AltStore also work, but with a free Apple ID the app expires every 7 days.

## 3. Spotify without Premium (nothing to set up)
1. Open Spotify and play any song, then open CarDeck. Title, art and controls should appear.
2. To add favourites: in Spotify, Share > Copy link. In CarDeck, green tile > Favourites > paste > Add.
3. Tapping a favourite flips to Spotify for a few seconds, presses play and returns. If it doesn't
   return, tap the back arrow at the top left.
- Search opens Spotify's own search, because Spotify's song library is closed to apps without Premium.
- Spotify's free-account ads and limits still apply.
- This uses private iOS features. Install with TrollStore so the permissions are kept.

If you get Premium later, create an app at developer.spotify.com/dashboard with redirect URI
`http://127.0.0.1:8888/callback`, add your account under User Management, and enter the Client ID in Setup.

## 4. Connect Pocket Casts
CarDeck > Setup > email and password > Sign in. If you normally use Google or Apple to sign in,
set a password with Pocket Casts' password reset first.

## Using it
- Left bar: green tile = Spotify, red tile = Pocket Casts, grid = Now Playing.
- Accent colour and glow follow the album art. Black and white covers use the default colour.
- Pocket Casts: Up Next, In Progress, New, Podcasts. Back 15 s, forward 30 s, speed button.
- The screen stays awake, so keep the phone on a charger. The animations use some extra battery.

## Limits
- Pocket Casts has no official public API. CarDeck uses the one its web player uses, which can change.
- Up Next auto-advance may pause with the screen off. Played episodes aren't removed from Up Next.
- Mount the phone and set up what you want to hear before driving.
