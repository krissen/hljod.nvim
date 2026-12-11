# hljod.nvim i Neovide: statisk skiss (grind B, kontur före körbar mock)

Status: statiska textskisser 2026-12-11 för beslut om layouten innan någon körbar mock byggs (ORDER 4). Mätningarna som skisserna bygger på står i designtillägget (b') i `docs/design.md`. Båda skisserna visar samma fönstergeometri: ett smalt vågformsfönster överst för korrfilen under, ingen separat mpv-yta och ingen högerpanel.

Mått, ungefärliga men som avsikten: Neovide-fönstret cirka 170 kolumner brett och 46 rader högt; vågformsfönstret tar de översta 3 raderna över hela bredden (rad 1 vågform som blocktecken, rad 2 loopspannets streck under motsvarande kolumner, rad 3 tidsangivelser och läge); korrfilen fyller resten (cirka 40 rader) från rad 4; statusraden längst ner visar läge, hastighet och position. Vågformen visar ett 120-sekundersfönster över 160 kolumner, det vill säga 0,75 sekunder per kolumn, och panorera så att uppspelningspositionen hålls ungefär en tredjedel in från vänster; i loopläget låses fönstret i stället så att hela spannet med cirka 10 sekunders marginal syns.

## Läge 1: "lyssna och nicka" (löpande uppspelning)

```text
┌─ tone_korr.txt ─ vågform 120 s ───────────────────────────────────────────────────────────────────────────────┐
│ ▁▁▂▂▃▃▃▄▄▄▅▅▅▆▆▆▆▇▇▇▇██▇▇▆▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▄▅▅▆▆▇▇██▇▇▇▆▆▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▅▅▆▆▇▇▇██▇▇▆▆▅▅▃▃▂▂▁▁▂▂▃▃▄▄▅▅▆▆▇▇█▇▆▅▅▄▃▃▂▂▁▁▂▃▃▄▄▅▅▆▆▇▇▇▇██▇▆▅▅▃▃▂▁▁▂▂▃▃▄▅▅▆▆▇▇█▇▇▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▃│
│                                                                                                                    │
│ 03:40          04:00          04:20          04:40          05:00          05:20          05:40      ▲ pos 04:52   │
├────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤
│ [03:41.20] SPEAKER_00: … och så sa hon att mötet börjar redan på torsdag morgon, │
│ [03:48.65] SPEAKER_00: eftersom tåget …                                        │
│ [03:55.10] SPEAKER_01: mm, det hade jag inte sett.                              │
│ [04:02.30] SPEAKER_00: nej, det kom med kort varsel i går kväll.                │
│ [04:09.80] SPEAKER_00: vi får väl se vem som hinner läsa handlingarna innan.    │
│ [04:17.45] SPEAKER_01: jag har läst dem, och det är tre sidor om budgeten som   │
│              inte stämmer med förra årets siffror.                             │
▸[04:24.90] SPEAKER_00: det var just det jag ville fråga om, för i tabellen står  │  ← aktuell rad (extmark), hörs nu
│              det 1,4 miljoner men i texten 1,04 miljoner.                       │
│ [04:33.15] SPEAKER_01: …                                                          │
│ [04:41.00] SPEAKER_00: …                                                          │
│   ⋮ (cirka 40 rader korrfil synliga)                                             │
├────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤
│ HLJOD  löpande  100%  pos 04:52 / 10:00  rad 41                                 │
└────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

Att läsa i skissen: uppspelningspositionen är en markerad kolumn i vågformen (i implementationen en extmark över ett tecken på rad 1, här antydd med `▲ pos` på rad 3); det finns inget loopspann att rita i löpande läge, så rad 2 är tom; aktuell rad i texten är markerad med extmark (`CursorLine`-liknande bakgrund) och markören står där användaren lämnade den — i löpande läge flyttar ljudet aldrig markören om inte följväxeln är på; inget original är synligt i detta läge (maskinversionen visas först i loopläget, se nedan; den sekundära undertexten i mpv:s fönster finns inte eftersom mpv kör utan fönster när editorvågformen används).

## Läge 2: "loopa och rätta" (samma tangentväxel, efter tryck vid 04:52)

```text
┌─ tone_korr.txt ─ vågform 120 s ───────────────────────────────────────────────────────────────────────────────┐
│ ▁▁▂▂▃▃▃▄▄▄▅▅▅▆▆▅▅▃▃▂▂▁▁▂▂▃▃▄▄▅▅▆▆▇▇██▇▇▇▆▆▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▅▅▆▆▇▇▇██▇▇▆▆▅▅▃▃▂▂▁▁▂▂▃▃▄▄▅▅▆▆▇▇█▆▅▅▄▃▃▂▂▁▁▂▃▃▄▄▅▅▆▆▇▇▇▇██▇▆▅▅▃▃▂▁▁▂▂▃▃▄▅▅▆▆▇▇█▇▇▆▅▅▄▄▃▃▂▂▁▁▂▂▃▃▄▃│
│                                  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━                                      │
│ 04:20          04:30          04:40          04:50          05:00          05:10          LOOP 04:32–05:02      │
├────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤
│ [04:17.45] SPEAKER_01: jag har läst dem, och det är tre sidor om budgeten som   │
│              inte stämmer med förra årets siffror.                             │
│ [04:24.90] SPEAKER_00: det var just det jag ville fråga om, för i tabellen står  │
│              det 1,4 miljoner men i texten 1,04 miljoner.                       │
│ [04:33.15] SPEAKER_01: det har du rätt i, det måste vi rätta i handlingen.       │
│ [04:41.00] SPEAKER_00: …                                                          │
│   maskin: [04:49.60] SPEAKER_01: jag ska kolla upp det tills på fredag           │  ← referensrad (mini.diff virtual line)
│ [04:49.60] SPEAKER_01: jag ska kolla upp det [[innan]] fredag                    │  ← rättad rad (den hörda), ändring markerad
│              ████ CURSOR vid textens början                                       │
│ [04:57.20] SPEAKER_00: …                                                          │
│   ⋮                                                                              │
├────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┤
│ HLJOD  LOOP 04:32–05:02  140%  pos 04:36 (omspelning)  overlay PÅ                │
└────────────────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

Att läsa i skissen: växlingen skedde vid position 04:52 — ljudet spolades tillbaka 20 sekunder (N) till 04:32 och spannet 04:32–05:02 (M = 30 s) loopas nu; spannet är markerat på vågformsrad 2 (streck under motsvarande kolumner, i implementationen en extmark över rad 2) och gränstiderna står på rad 3; markören står på den hörda raden (04:49.60-raden som spelades vid tangenttrycket 04:52, vid textens början) redo för rättning, medan extmarken för aktuell rad följer ljudet inuti loopen och kommer att vandra mellan spannets rader vid varje omspelning utan att flytta markören; under den rättade raden syns mini.diff-overlayen: maskinversionens motsvarande rad som virtuell referensrad överst (`maskin:`) och de ändrade orden markerade i själva raden — overlayen är på exakt så länge loopläget är på; vid växling tillbaka till löpande läge rensas loopmarkeringen, overlayen stängs av och uppspelningen fortsätter från aktuell position utan sök.

## Vad skissen medvetet inte visar

Sekundär undertext i ett mpv-fönster (ersatt av overlay + radmarkering enligt designtillägget b'), någon högerpanel eller diff i andra fönstret, och själva mpv-fönstret som tillval när editorvågformen är av — de tre är medvetna avgränsningar att godkänna eller ändra vid grinden, inte förbiseenden; höjderna ovan (3 rader vågform) är ett förslag som kan justeras till 1 rad (bara blocken, utan streck- och tidrader) om Kristian vill ha ännu tunnare band.
