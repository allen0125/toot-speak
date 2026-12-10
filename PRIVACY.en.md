# Toot Speak Privacy Policy

Last updated: 10 December 2026

This is a translation of the Chinese privacy policy. If the two differ, the Chinese version applies.

## Lessons and study records

Toot Speak needs no account. The audio and transcripts you import are copied into the app's library. Lessons, analysis notes, study progress, dictation records, retelling drafts and saved words are stored on your device. The developer runs no server that receives this content, and the app contains no advertising or tracking tools. Whether system backups include the app's data depends on your device and backup settings.

## iCloud sync

When you are signed in to iCloud, the app can sync your library (collections, lesson audio, transcripts, timings and analysis notes), study progress, daily study records, retelling drafts, saved words and appearance settings between your devices through your private iCloud database. This data is stored in your own iCloud account, uses your iCloud storage, and is kept by Apple under its privacy policy; the developer cannot read it. API keys, practice recordings and AI service settings are not synced.

You can turn sync off at any time in Settings › iCloud Sync; the data on your device stays. To delete the copy in iCloud, remove Toot Speak's data in the system Settings › Apple Account › iCloud › Manage Storage. The app then turns sync off by itself, and the data on your device is not affected.

## Sharing through iCloud links

With iCloud sync on, you can create an iCloud link for a collection. The collection's lessons, audio and analysis notes stay in your iCloud; nothing is uploaded to the developer or a third-party cloud drive. Anyone with the link who has Toot Speak and an iCloud account can import a copy of the collection into their library, and they leave the share automatically once the import is done. Your study progress, saved words and other collections are not shared. You can reset the link or stop sharing at any time from the collection's menu; people who already imported keep their copies. Share only material you have the right to share.

When you open a link someone else shared, the app joins the share with your iCloud account, downloads the collection and then leaves the share; the sender can see you as a participant in iCloud until you leave.

## Microphone and speech recognition

When you import a lesson, the app uses the on-device speech recognition model to write a transcript or correct the timings. The model may need to be downloaded from Apple the first time. During practice, the app uses the microphone only when you start recording. Your latest practice recording is kept in a temporary file so you can play it back, and the next recording replaces it. Neither lesson audio nor practice recordings are sent to an AI analysis service. You can manage these permissions in the system Settings.

## Optional AI analysis

You can set up an AI service yourself, or a model on your local network. Before lesson text is first sent to the chosen service, the app shows you the recipient and asks for your consent. Automatic analysis after import is off by default. You can withdraw permission in Settings › AI Analysis and keep using the app's offline study features.

During analysis, your device sends the lesson title, the full lesson text and the sentence numbers directly to the service address you set up. Requests also include the model name, the explanation level and the instructions needed to write the notes. One lesson may be split into several requests, and each may include the full text as context. Practice recordings, dictation answers, retelling drafts and study statistics are not sent with analysis requests.

API keys are stored in the system Keychain. When fetching models, testing the connection or analysing a lesson, the app sends the key you set up to that service to sign in. The connection test uses a fixed test text. The receiving service can see network information such as your IP address. Local network permission is used to connect to the computer you specify, such as one running Ollama or LM Studio.

Before choosing a service, read its data processing terms, including whether it keeps requests, for how long and how to delete them. Withdrawing permission in the app stops further lesson text from being sent. For content a recipient has already received, ask for deletion through that service's account or privacy channels.

## Sharing and deletion

An exported course pack contains the collection and lesson names, lesson audio, transcripts, timings and any analysis notes. You decide where the file is stored and who it is shared with. Course packs contain no API keys, practice recordings or personal study progress.

Deleting a lesson or collection in the library deletes the app's copy of those lessons and their notes; with iCloud sync on, they are also deleted from iCloud and your other devices. The original files, course packs you exported earlier and your study records are kept. You can remove saved words in Words. To clear all local lessons and study records, delete the app from your device. Clear the keys in the Keychain one by one before deleting the app; you can also revoke keys with the AI service provider. System backups and copies you have already shared need to be managed separately.

## Contact

For privacy questions, contact the developer through the [Toot Speak support page](https://github.com/allen0125/toot-speak/issues). The page is public, so do not include keys, private lesson text, recordings or other personal information in your message.
