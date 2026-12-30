<!-- Everything Absorb Dev adds to upstream Absorb, newest first, always as
     bullet points. Add a bullet with every change you'd notice in the app;
     the Test APK workflow uses this file as the release notes. -->

Based on upstream Absorb 1.16.5 Beta 1 (build 323).

## 30 December 2026

- Fell asleep: the picked night has a button that plays from where you dozed off, and tapping a night brings its times into view
- Fell asleep: every night your watch recorded in the past month, with the book you fell asleep to; tap one to go to that spot, whichever book it was
- Fell asleep: looks back a month instead of a week
- Fell asleep: places in the book read "2h 50m into the book", so they can't be mistaken for a time of night
- Fell asleep: includes nights played in another app or on another device, or before a reinstall, from your server
- Fell asleep: picked the wrong spot? Open it again later: it still shows that night, and one button takes you back to where the book was before you jumped
- Fell asleep: the night no longer disappears into the morning's listening when the book was still playing as you woke up
- Fell asleep: shows what has arrived from your watch (the latest night, the times, and which app sent it), or says that nothing has and what to turn on
- Fell asleep: also says when you only dozed off after the book had stopped
- **TinyASR** by Telegram is the new default for transcription: about three times as fast as Parakeet, a tenth of the memory, over 70 languages
- TinyASR works out which language a book is read in and fetches that language by itself on Wi-Fi (30 to 40 MB); you can also set the language yourself
- Fixed: TinyASR languages now download (they were wrongly rejected as damaged)
- Went through everything this fork adds, looking for bugs, and fixed:
- Transcribe whole book: skipped up to two minutes at the start of a file in books with several files, and after a hiccup in the connection
- Transcribe whole book: streamed books stopped once the sign-in expired, runs over six hours could be killed by Android, and a double tap started two at once
- Bookmarks and the live transcript no longer have to wait for the whole-book job to finish
- Transcripts lost a sentence where new text met old, and a whole transcript if the app was killed while saving it
- A model download that stalls now gives up after 30 seconds, and Cancel works right away
- Fell asleep: Go back now also saves the place it returns to, picks the newest one if you listened on another device, and never touches another book
- Fell asleep: a dropped connection no longer counts as you being awake, and jumping back a chapter no longer splits the night in two
- Fell asleep: also right after starting another book, when the book ran out overnight, and when a bedtime app and the watch both record sleep
- Fell asleep: works for nights on a Chromecast
- Fixed: transcripts no longer cut words in half every 30 seconds, with any engine
- Fell asleep: connect your watch's sleep through Health Connect to see when you dozed off, and which plays you slept right through (Amazfit, by way of the Zepp app)
- Brought in everything from upstream Absorb 1.12.1 to 1.16.5 Beta 1, 492 changes, including:
- A paused book no longer starts by itself when headphones connect or disconnect
- No extra rewind after jumping somewhere while paused
- Playback History is a timeline for each day
- New player looks and card layouts
- Live transcript loads only the part of the book it needs
- Sleep detection with the Absorb app for Wear OS watches (for Amazfit, see above)
- **Transcribe whole book** is now the **Transcribe** tile in the book details

## 29 December 2026

- Fell asleep: **Listen in** at points across the stretch you slept through, with the list staying open and a Go back button
- Fell asleep: works when the book isn't loaded in the player, as in the morning
- Fell asleep: a night played without a sleep timer points to where you dozed off, not to the morning
- Fell asleep: quick play-and-pause presses in the night count as one short play
- Fell asleep: listening on another device no longer shows up as listening here
- Fell asleep: opening the app while the sleep timer runs counts as being awake
- Fell asleep: works for podcast episodes, each with its own history
- Downloaded and offline books record their position about once a minute, so nights show up for them too
- Playback History shows when another app paused the book

## 2 November 2026

- Fell asleep: plays under three minutes are hidden behind a button
- Fell asleep: the stretch the sleep timer ended is picked first
- Test builds are always signed with the same key, so they update each other

## 25 October 2026

- Fell asleep: finds listening that started or stopped without a play or pause entry
- **Recent app exits** in Settings → Issues & Support shows why Android closed the app
- The settings version line shows which build is installed

## 24 October 2026

- **Where did I fall asleep?** in the card's More menu and in Playback History, with the last sign of you in each stretch
- Fell asleep: jump to a clock time
- Fell asleep: read what was playing and tap the last line you remember
- Shaking, snoozing and setting the sleep timer are kept in Playback History
- Playback History keeps many more nights
- **Parakeet Redux** as a second transcription engine: 25 European languages with punctuation, about a 260 MB download
- **Transcribe whole book** from the book details, in the background, and it carries on where it left off

## Installing

- Installs as **Absorb Dev**, beside the regular app; Android arm64 only
- Updates over builds from 2 November 2026 (`a9679987`) on; for older ones back up your settings and uninstall Absorb Dev first
- The signing key is public, so only install Absorb Dev from this repository
- TinyASR: Telegram, Apache 2.0
- Parakeet: NVIDIA Parakeet TDT 0.6B v3, made smaller by Moondream, CC BY 4.0
