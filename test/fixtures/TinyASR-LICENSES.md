# Speech test fixture licenses

These fixtures are isolated test data, not application assets, models, or
end-user recordings. They are never packaged or synced by Mango.

- `tinyasr-english.m4a` — original synthetic TTS utterance, generated with
  FFmpeg flite. "Tomorrow we will review the project notes and agree the schedule."
  The synthetic utterance itself is supplied for software testing.
- `tinyasr-russian.m4a` — first 15 seconds of
  [Ru-Russian language part 1 About title.ogg](https://commons.wikimedia.org/wiki/File:Ru-Russian_language_part_1_About_title.ogg),
  speaker [Kanphis](https://commons.wikimedia.org/wiki/User:Kanphis), 24 January
  2017, derivative of the [Russian-language Wikipedia article](https://ru.wikipedia.org/wiki/Русский_язык)
  and its authors. Abridged and AAC-transcoded for testing. This derivative
  audio is licensed separately under
  [CC BY-SA 3.0 Unported](https://creativecommons.org/licenses/by-sa/3.0/).
  Original OGG SHA-256: 76b0a64be491f54b26ff718e4fcdbc0b355d0e60ac454d999983f458a39ee7f2.
- `tinyasr-ukrainian.m4a` — AAC transcode of
  [Spoken sample of Ukrainian, from the CIA World Factbook.ogg](https://commons.wikimedia.org/wiki/File:Spoken_sample_of_Ukrainian,_from_the_CIA_World_Factbook.ogg),
  CIA, 22 June 2023, [US Government public domain](https://en.wikipedia.org/wiki/Copyright_status_of_works_by_the_federal_government_of_the_United_States).
  Original OGG SHA-256: a7753b65b3bd5f9589e2c289b91f1c21c750c226aa42918d758a70e5c5c3b59e.

AAC conversion: `ffmpeg -i input.ogg -t 15 -vn -ac 1 -c:a aac -b:a 64k output.m4a`.
The original speech content is not modified except for duration and encoding.
