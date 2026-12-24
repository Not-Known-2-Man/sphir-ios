# App Store Connect metadata — Sphir 1.0

## App name
Sphir

## Subtitle (≤30)
Capture, collect, organize  (26)

## Primary category
Productivity  (suggested secondary: Utilities)

## Keywords (≤100, comma-separated)
save,read later,bookmarks,collections,links,screenshots,OCR,notes,capture,organizer,share,clip
(94 chars)

## Promotional text (≤170, optional, editable anytime)
Save links, screenshots, and photos into calm collections, right from the share sheet. Private by default, and in sync with the Sphir website.

## Description (≤4000)
Sphir is a calm space to capture and collect the things that matter to you — articles, links, screenshots, and photos — organized into tidy collections you actually revisit.

Save from anywhere. Tap Share in Safari or another app and send a page, link, image, or note to Sphir. Or add cards right inside the app.

Cards that fill themselves in. Paste a link or pick a photo and Sphir suggests a title, description, and type with the help of Claude, an AI by Anthropic. The app asks before it uses AI, and you can turn it off or keep your photos out of it at any time. You can edit everything.

Everything in its place. Group your cards into collections, browse them in a clean grid, and open any card for the full picture.

Find it fast. Search your collections and cards by title, content, and tags.

Private by default. New cards and collections are private until you decide otherwise. You can open a collection to the people who follow you, or make it public. You can report content and block people.

Your library, wherever you sign in. Create an account and your cards are stored on Sphir's servers and synced with the Sphir website. No ads, no tracking, and we do not sell your data. You can delete your account and its data in Settings.

FEATURES
• Save to Sphir from the iOS share sheet
• Automatic link previews (title, description, image)
• AI suggestions for links, photos, and screenshots
• Text recognition for screenshots and photos (English and Spanish)
• Capture from your photo library, the camera, a pasted link, or by hand
• Private, followers-only, and public collections
• Search across collections and cards
• Add, edit, and delete cards offline; changes are sent when you reconnect
• English and Spanish

Sphir keeps capture simple and your collection calm.

## What's New (1.0)
First release. Capture links, screenshots, and photos into private collections; save from the share sheet; get link previews and AI suggestions; and sync with the Sphir website.

## Support / Marketing URLs
- Support URL: https://sphir-web.onrender.com/support
- Marketing URL (optional): https://sphir.io
- Privacy Policy URL (required): https://sphir-web.onrender.com/privacy

The app opens the same pages (`LegalLinks.swift`), plus `/terms`. They go live when
the website with these pages is deployed: check them, and the contact address on
them, before submitting. On 2026-12-24 sphir.io/support and sphir.io/privacy
redirected to the sphir.io home page, so they cannot be used.

---

# Privacy — App Privacy questionnaire

Summary: **Sphir collects data.** It has accounts and a server (hosted on
Render) that stores the user's cards, collections, and images.

- "Do you or your third-party partners collect data from this app?" → **Yes**
- Every type below: purpose **App Functionality**, **linked** to the user, **not
  used for tracking**.

| App Store data type | What it is in Sphir | In `PrivacyInfo.xcprivacy` |
|---|---|---|
| Name | Account name | Yes |
| Email Address | Account email | Yes |
| User ID | Username and account ID | Yes |
| Contacts | Who the user follows and who follows them (social graph). The phone's address book is never read. | Yes |
| Photos or Videos | Images added to cards | Yes |
| Other User Content | Cards, collections, links, tags, and text found in images | Yes |

The questionnaire and the privacy manifest must match. Location is not declared: the
app never reads the GPS data of a photo.

Notes / justification (for your reference, not entered verbatim):
- **Camera / Photos:** used only to create cards. Photos are picked via the
  out-of-process system picker (PHPickerViewController). Images added to a card
  are uploaded to the Sphir server while the user is signed in.
- **AI (Anthropic):** the app asks once, before the first use. With "No AI" nothing is
  sent. With "Allow", links are sent as the page's address and text, and photos and
  screenshots as the image and its text (Settings can limit them to the text).
  Collection names are sent too. Name, email, and password are not.
- **Link previews:** the Sphir server requests the page the user adds.
- No tracking, no ads, no analytics SDKs, no IDFA → **App Tracking
  Transparency not required.**

Usage-description strings shipped in the app:
- Camera: "Sphir uses the camera to capture photos for your cards"
- (Photos: none needed — PHPicker requires no photo-library permission.)

---

# Age Rating questionnaire → 16+ expected

Content questions, all **None / No**:
- Cartoon or Fantasy Violence: None
- Realistic Violence: None
- Prolonged Graphic or Sadistic Realistic Violence: None
- Profanity or Crude Humor: None
- Mature/Suggestive Themes: None
- Horror/Fear Themes: None
- Medical/Treatment Information: None
- Alcohol, Tobacco, or Drug Use or References: None
- Simulated Gambling: None
- Sexual Content or Nudity: None
- Graphic Sexual Content and Nudity: None
- Contests: None
- Gambling and Contests: No

Capabilities:
- Unrestricted Web Access: **Yes**. A card's link opens in a web view inside the
  app, where the user can follow links to any page.
- User-Generated Content: **Yes**. Users can make collections public and see
  other people's public collections. The app has Report (profile, collection, card),
  Block, and a contact address. `SphirAPI/scripts/reports.js` lists reports and hides
  content. There is no automatic filter of objectionable content, which guideline 1.2
  also asks for.
- Messaging and Chat: No
- Social Media (if asked): the app has profiles and followers but no feed. Decide
  with the definition shown in App Store Connect.

Expected result: **16+**, because of the web access answer. App Store Connect
calculates the final rating.

---

# Other App Store Connect fields
- Bundle ID: com.Sphir
- SKU: sphir-ios-1
- Version: 1.0
- Copyright: © 2026 (your name / company)
- Sign-in required to review? **Yes**. Guests can look around, but saving to the
  server, AI, and followers need an account. Enter a demo account in App Store
  Connect, never in this file.
- Export compliance: uses only standard HTTPS/system encryption → typically
  "does not use non-exempt encryption" = **No** custom encryption.
