# Korrläsningsverktyg för hljod-transkript: kravutkast (2026-12-11)

Förlaga: Kristians arbetsgång i Transcribe!, med vim och kontinuerlig kompilering.

## Layout (tiling)

- Överst ett smalt band med ljudet: vågform med uppspelningsposition och det aktiva loopspannet markerat.
- Vänster: korrfilen i Neovim/Neovide (ett segment per rad, `[mm:ss.cc] TALARE: text`).
- Höger: rullande undertext eller renderat resultat, med original och reviderad version sida vid sida eller som diff.

## Uppspelning

- Två lägen som växlas med en tangent:
  - **Löpande:** spelar på, och markeringen följer segmentet som hörs.
  - **Loop:** vid växlingen spolar den tillbaka N s (förval 20) och loopar ett spann på M s (förval 30) tills spannet flyttas fram för hand, när man har hört rätt. N och M ställs in.
- Flytta spannet framåt och bakåt.
- Spela och pausa, fortsätt, spela från radens tidsstämpel, ±3 s.
- Hastighet: 70, 100 och 140 % samt ±3 % (som Transcribe!-tangenterna i `~/.config/nvim/docs/keybshortcuts/cheatsheet.tex`).

## Text

- Den aktuella raden markeras och undertexten rullar med ljudet.
- Original och reviderad version visas samtidigt.
- När filen sparas uppdateras den reviderade undertexten.
- Senare: korrfilen jämförs med maskinversionen och blir `corrections.json`, så att `transcript2pandoc --corrections --annotated` bygger det korrlästa dokumentet.

## Möjlig billig väg (att pröva mot bevakningen)

mpv har mycket av detta inbyggt: A–B-loop (`ab-loop-a/b`), hastighet, vågform via `--lavfi-complex` (showwaves), två undertextspår samtidigt (`secondary-sid`: originalet som sekundärt spår, det reviderade som primärt) och `sub-reload` när filen sparas. Neovim styr mpv över IPC-socketen. Det som behöver byggas är i så fall loopläget (spola tillbaka N s, loopa M s, flytta spannet), synk mellan rad och tid, och srt ur korrfilen när den sparas.
