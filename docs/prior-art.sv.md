# Prior art: korrläsning av maskintranskript med ljud i mpv

Uttagsdatum 2026-12-11. Repo-uppgifter (stjärnor, licens, senaste push) är lästa med `gh api` samma dag. README och källkod är lästa där det anges; det som bara kommer från sökträffar eller som inte kunnat verifieras är märkt `[ej verifierat]`. Ingen kod har skrivits.

## Sammanfattning

Det finns ingen färdig lösning för det beskrivna arbetsflödet (rad per segment med `[mm:ss.cc] SPEAKER: text`, mpv styrd från Neovim, hastighet i procent, auto-paus, markör som följer uppspelningen). Närmast är `tsv_edl.vim` (Vim, aktivt, mpv-IPC via socat) och `subed` (Emacs, mogen, bäst designad). De Neovim-plugins som är uttryckligen gjorda för transkription är antingen övergivet (`transcribe.nvim`, 2019, Python-remote-plugin) eller nytt, ickelicensierat och för begränsat (`transcript-audio-controller`). Rekommendation: bygg själv en tunn Lua-plugin över mpv:s JSON-IPC, med `subed` som designförebild, och håll IPC-kärnan så generell att TUI och webb kan återanvända protokollet och tangentschemat. Ingen TUI-motsvarighet finns att återanvända.

## 1. Neovim- och Vim-plugins som styr mpv

| Namn | URL | Senaste push | Stjärnor | Licens | Kommentar |
|---|---|---|---|---|---|
| tsv_edl.vim (rCut) | https://github.com/scateu/tsv_edl.vim | 2026-09-07 | 105 | GPL-3.0 | Vim (inte Neovim-specifik). Mest relevant. |
| transcribe.nvim | https://github.com/gaalcaras/transcribe.nvim | 2019-02-07 | 12 | GPL-3.0 | Byggd för transkription, men övergiven. |
| transcript-audio-controller (`transcript-audio.nvim`) | https://github.com/PatJRobinson/transcript-audio-controller | 2026-10-03 | 0 | ingen licens angiven i API:t | Ny, ren Lua, enkel. |
| ass-mpv.nvim | https://github.com/liraymond04/ass-mpv.nvim | 2025-06-29 | 1 | GPL-3.0 | Bara .ass; README i princip tom. |
| ass.nvim | https://github.com/arch1t3cht/ass.nvim | 2024-09-04 | 8 | MIT | Genvägar för .ass-redigering; mpv-IPC ej verifierat. |
| vimpv.nvim | https://github.com/rsuu/vimpv.nvim | 2021-12-07 | 3 | MIT | "edit ass subtitle"; ej läst närmare. |
| neovim-shownoter | https://github.com/SteamLUG/neovim-shownoter | 2017-12-22 | 4 | GPL-3.0 | Tidsstämpel per rad, sök till raden; gammal mpv-slave-teknik `[ej verifierat]`. |
| nvim-yt-player | https://github.com/sanjay-np/nvim-yt-player | 2026-11-13 | 20 | MIT | Musikspelare via mpv + `vim.uv`-pipe. Visar tekniken, inte arbetsflödet. |

`tsv_edl.vim` (README läst). Kan: starta mpv med `--input-ipc-server=/tmp/mpvsocket --pause`; spela och pausa; flytta markören och söka dit (`h/l/j/k` omdefinierade); spela rad och stoppa vid radens slut (via ffplay eller mpv); `S` synkar vim-markören till mpv:s position, och `gS` gör det periodiskt varje sekund (timer) med mellanslag som paus/återställ; `gi/go` och `-` skriver mpv:s nuvarande tid in i raden ("mycket användbart när man lägger tidskoder i en ren textutskrift"); återanvänder en redan körande mpv med samma socket. Kan inte: hastighetstangenter, auto-paus eller återhopp vid paus, procentstyrning. Teknik: `system('echo {json} | socat - /tmp/mpvsocket')` per kommando, alltså en ny anslutning varje gång (dyrt och blockerande; och mpv glömmer observerade egenskaper vid frånkoppling, se avsnitt 5). Kräver `socat` och `jq`, vilka saknas på kedar just nu.

`transcribe.nvim` (README läst, och författarens motivering). Kan: ladda fil eller URL, paus, hastighet i steg om 0,1, sök ±15 s, infoga aktuell tid, hoppa till tidskod på raden eller under markören, och ett "sync mode" som håller uppspelningen i takt med markörens rad via tidskoder. Kan inte: procent, auto-paus, markör som följer ljudet (sync går åt andra hållet). Teknik: Neovims Python-remote-plugin plus python-mpv; kräver `:UpdateRemotePlugins`. Författaren valde bort mpv:s slave-läge eftersom det var opålitligt vid upprepad användning. README säger själv "very early stage". Inga commits sedan 2019.

`transcript-audio-controller` (README läst). Kan: en `:Audio`-kommandorad (load, play, pause, toggle, speed 0–200 %, seek absolut, forward/back i exakt 5/10/30 s, time), normalläges-tangenter under `<leader>a`, notationsgenvägar för samtalsanalys i insert-läge, socketväg via `TRANSCRIPT_MPV_SOCKET`. Kan inte (uttryckligen enligt README): starta mpv, tidsstämplar, bokmärken, statusvisning som uppdateras löpande. Teknik: engångskommandon över Unix-socket med `vim.uv`. Saknar licens, så koden får inte återanvändas rakt av; idéerna (ett kommando, socketväg via miljövariabel, notation) går bra att låna.

GitHub-sökning på kombinationer av mpv, vim, neovim, transcribe och subtitle gav inga fler relevanta träffar. `AndrewRadev/subtitles.vim`, som `transcribe.nvim` länkar till, finns inte längre (404). Awesome-neovim och dotfyle har jag inte kunnat söka i strukturerat; träffarna ovan kommer från GitHub-sökning och websökning, så en plugin som bara listas där och saknar GitHub-träffar på dessa ord kan ha missats `[ej verifierat]`.

## 2. subed (Emacs) och Emacs-granntrakten

subed: https://github.com/sachac/subed (spegel på Codeberg), 223 stjärnor, push 2026-11-30, GPL-3.0-or-later (SPDX-rad i filerna), på NonGNU ELPA. Format: SRT, VTT, ASS, TSV. README och `subed-mpv.el`, `subed-common.el`, `subed-config.el` lästa.

Hur den synkar:
- En mpv-process per buffert med `--input-ipc-server=<socket-dir>/<buffert>` och `--idle`; standardargument `--osd-level=2 --osd-fractions --keep-open=yes`. Socketkatalogen ligger under `temporary-file-directory`.
- Emacs ansluter med `make-network-process` över Unix-socket, med en lista av fördröjningar för återförsök (mpv är inte uppe direkt). Anslutningen hålls öppen, och Emacs skickar `observe_property` för `time-pos`, `speed` och `audio-delay`; det är det som matar "markören följer spelaren".
- Två oberoende växlar: `C-c ,` (spelaren söker till markörens undertext när markören flyttas) och `C-c .` (markören följer den undertext som spelas).
- `M-SPC` spelar/pausar; `M-j` hoppar till aktuell undertext; `C-c C-l` loopar aktuell undertext, med `subed-loop-seconds-before/after` för marginal.
- Pause-while-typing (`C-c C-p`): ett `post-command-hook` pausar (eller saktar till inställd hastighet; `subed-playback-speed-while-typing`, standard 0 = paus) vid första tangenttryckningen, och en timer återupptar efter `subed-unpause-after-typing-delay` (standard 1,0 s) utan skrivning. Variabeln `subed--player-is-auto-paused` skiljer automatisk paus från användarens egen paus, så att en manuellt pausad spelare inte startas av timern. Ingen återspolning vid återupptagning finns; jag hittar inget "rewind" i koden.
- Start/stopp från spelarens position (`C-c [`, `C-c ]`), uppdelning vid spelarens position (`M-.`), ominläsning av undertexten i mpv vid sparning, vågform (valfri), `subed-align` mot aeneas.

Värt att låna: (a) en persistent anslutning med `observe_property time-pos`; (b) skiljet mellan auto-paus och användarpaus; (c) de två synkriktningarna som separata växlar; (d) loopmarginal före/efter; (e) timer med fördröjning för återstart; (f) ett socket per buffert. Det som saknas i subed för våra behov: återhopp (rewind) vid paus och hastighet i procent med tangenter.

Närliggande Emacs-paket: `mpv.el` (https://github.com/kljohann/mpv.el, 157 stjärnor, GPL-3.0, push 2024-11-21, "control mpv for easy note taking") och `org-media-note` (https://github.com/yuchen-lea/org-media-note, 283 stjärnor, GPL-3.0, push 2026-11-06). Båda är anteckningsverktyg med tidsstämplar i org-läge, inte korrekturläsning av transkript; inte närmare lästa.

## 3. TUI för undertext eller transkript med ljud

Inget funnet. GitHub-sökningar på transkriberings-TUI gav enbart TUI:er som kör Whisper (till exempel `daniianto/whisperx-TUI`, `shamika-tissera/transcriber-tui`, `anoted`), inga som låter en korrigera ett transkript mot ljudet. Websökningen nämnde `stttui` och `cli-whisperer` (Textual), men de gäller livetranskribering. Slutsats: en minimal TUI har ingen förebild att återanvända. Den kan byggas på samma mpv-IPC-kärna (Python/Textual eller Lua), men det är ett separat spår och bör vänta tills Neovim-varianten fungerar.

## 4. Webb- och skrivbordsverktyg

oTranscribe (https://github.com/oTranscribe/oTranscribe, MIT, 1230 stjärnor, push 2026-08-10). README: Esc = paus, F1 = spola bakåt, F2 = spola framåt, F3/F4 = hastighet, Ctrl+J (Cmd på Mac) = infoga tidsstämpel (tidsstämpeln enligt sökträff på webbplatsen; ej kontrollerad i källan). I `player.js`: `skipTime = 1.5`, `speedIncrement = 0.125`, hastighet begränsad till 0,5–2. `play()` anropar `skip('backwards')` före uppspelning, så oTranscribe spolar alltså 1,5 s bakåt vid varje återstart. Det är det enda öppna verktyg jag funnit med dokumenterad rewind-on-resume. Spelaren är HTML5-audio, så ingen mpv. Hjälpsidan (otranscribe.com/help) gick inte att läsa med hämtningsverktyget.

Transcribe! (Seventh String), användarens tidigare verktyg. FAQ läst: kortkommandon konfigurerbara med "press"/"release"-kommandon; globala genvägar styr programmet medan ett annat program är i förgrunden; fast återstart från en position via LoopRecall; Enter återupptar paus (från version 9.20). FAQ nämner ingen automatisk återspolning. Det som användaren saknar i ett Neovim-läge är alltså "globala" tangenter: i Neovim finns de bara i normalläge/insert-läge i terminalen, så mappningar med Ctrl/Alt i insert-läge motsvarar bäst. macOS-globala tangenter kräver ett annat verktyg (till exempel Hammerspoon eller skhd) som i så fall skickar kommandon till mpv-socketen; det är ett möjligt tillägg som inte kräver editor-fokus.

noScribe (https://github.com/kaixxx/noScribe, GPL-3.0, 2290 stjärnor, push 2026-12-08, senaste version v0.8 enligt `gh`; datumet 2026-10-06). Editorn är en separat repo, `kaixxx/noScribeEditor` (GPL-3.0, 29 stjärnor, push 2026-10-05), vars README bara säger "work in progress". Jag fann ingen offentligt dokumenterad kortkommandolista; noscribe.de renderar utan text för hämtningsverktyget. `[ej verifierat]`.

Subtitle Edit (https://github.com/SubtitleEdit/subtitleedit, MIT, 15 289 stjärnor, push 2026-12-11). Kortkommandon ställs in i Options → Shortcuts; vågformsgenvägarna gäller bara när vågformen har fokus. En äldre genvägslista (4.0.7) innehåller "Play from just before text", "500 ms back/forward" och "Three seconds back"; "Play next" och "Play selection (repeat)" finns i rutnätet. Detta kommer från sökträffar, inte från källan `[ej verifierat]`. Ingen dokumenterad auto-paus.

Aegisub (https://github.com/TypesettingTools/Aegisub, 2088 stjärnor; fork arch1t3cht/Aegisub, 992). Enligt manualen kan man spela 500 ms före markeringens början, 500 ms efter slutet, första/sista 500 ms; äldre dokumentation binder dem till Q, W, E, D (andra listor T i stället för D). Waveformen kan följa uppspelningsmarkören (auto-scroll). Tangentbindningar är otydliga mellan källor `[ej verifierat]`. Idén "spela ett fönster runt raden" är värd att låna (jfr `subed-loop-seconds-before/after`).

aTrain: ingen dokumentation om editorns genvägar funnen; ej undersökt närmare.

Sunet Scribe (https://scribe.sunet.se, inloggning via institution): Sunets tjänst byggd på Whisper med KB-Whisper för svenska; webbredigering efter transkribering, talaridentifiering och export enligt NORDUnet-sidan och Sunet-wikins översikt. Filer raderas efter 7 dagar enligt KAU-sidan. Jag fann ingen offentlig dokumentation av editorns kortkommandon eller uppspelningsbeteende (KAU-sidan och wiki.sunet.se/display/scribe är översikter; NORDUnet-supportsidan gav 403). Den som har inloggning får titta i gränssnittet. `[ej verifierat]`.

Övriga öppna Whisper-redigerare, bara metadata verifierad (ej kortkommandon): Audapolis (https://github.com/bugbakery/audapolis, AGPL-3.0, 1912 stjärnor, push 2026-06-24), transcribee (https://github.com/bugbakery/transcribee, AGPL-3.0, 527), Buzz (https://github.com/chidiwilliams/buzz, MIT, 23 425; transkriptvisning med hastighetsreglage, enligt dess dokumentation), wscribe-editor (https://github.com/geekodour/wscribe-editor, MIT, 149, push 2024-08-16, editor för wscribe/faster-whisper-JSON), whisper-webui (oleksii-honchar, MIT, 0 stjärnor: klick på ord söker, aktuellt ord markeras), SyncScribe (shjala, 1 stjärna: fristående HTML med ordmarkering). WhisperX (https://github.com/m-bain/whisperX, BSD-2-Clause, 26 674) ger ordnivåtider som en "rullande" markering förutsätter; segmentformatet `[mm:ss.cc]` ger bara radnivå.

Mönster över verktygen för auto-paus och rewind-on-pause: (1) rewind vid återstart, fast 1,5 s (oTranscribe); (2) paus när man skriver, återstart efter inaktivitet, utan återspolning (subed); (3) Transcribe!-FAQ och noScribe: inget dokumenterat. En kombination av (1) och (2), med inställbara värden, är alltså inte gjord i något jag funnit.

## 5. Tekniska fallgropar (verifierade mot mpv:s dokumentation om inget annat anges)

mpv JSON-IPC (källa: `DOCS/man/ipc.rst` i mpv-repot):
- Aktiveras med `--input-ipc-server=<sökväg>`. Ett kommando är en rad JSON `{"command": [...]}` avslutad med `\n`; svaret är en rad `{"error":"success","data":...}`.
- Svar och händelser kommer på samma ström. Läs därför rad för rad och matcha svar med `request_id` (heltal; utan angivet id sätts det till 0). Händelser kan komma före svaret på ett kommando.
- `observe_property` förutsätter en öppen anslutning: stänger man den (till exempel ett `socat`-anrop per kommando) avregistreras observationerna. Detta är ett skäl att inte kopiera tsv_edl.vim:s metod med engångs-socat.
- mpv:s IPC servar inte socketen medan ett kommando exekverar; långa kommandon kan fördröja svar. Asynkrona kommandon finns (`"async": true`).
- mpv startas utan fönster och utan start av uppspelning med till exempel `--idle=yes --no-video --force-window=no --pause --keep-open=yes` (flaggorna `--idle` och `--keep-open` är verifierade i manualen; `--force-window=no` och `--pause` är standardflaggor jag inte läst närmare).
- mpv är inte installerat på kedar just nu (`which mpv` ger inget), och inte `socat` heller. Neovim är v0.12.7, så `vim.uv` finns. macOS-BSD:s `nc -U` finns i `/usr/bin/nc`.

Socket på macOS: `sun_path` är 104 byte (kontrollerat i SDK-headern `sys/un.h`), mot 108 på Linux. Använd en kort fast sökväg (till exempel `/tmp/korr-<hash>.sock`); `$TMPDIR` på macOS är lång (49 tecken här) och gör att längre filnamn lätt går över gränsen. Att socketfilen ligger kvar efter en krasch är en vanlig återstartsfälla; subed tar bort den och provar att ansluta med återförsök. (Annars inga macOS-specifika mpv-IPC-buggar funna i mpv:s issues; sökningen gav inga träffar.)

Sökning (seek) i mp3:
- `seek` med flaggan `relative` (standard) använder `keyframes`, medan `absolute` använder `exact` (`input.rst`). För korrläsning ska ±3 s därför göras som `["seek", -3, "relative+exact"]` eller som absolut sökning till `time-pos - 3`. `--hr-seek` har standardvärde `default`, "som absolute men aktiverar hr-seek för enbart ljud; exakt beteende är implementationsspecifikt och kan ändras".
- mp3 med variabel bithastighet (VBR) saknar sökbar position utan tabell. ffmpeg:s mp3-demuxer har flaggan `-usetoc` (använd Xing/LAME-tabell), och den är avstängd som standard (kontrollerat med `ffmpeg -h demuxer=mp3`, ffmpeg i `/opt/homebrew/bin`). Om och hur mpv:s lavf-demuxer hanterar detta har jag inte verifierat; i mpv kan flaggan sättas med `--demuxer-lavf-o=usetoc=1` `[ej verifierat]`. Marco Arments genomgång (marco.org, 2016) beskriver att Apples ramverk söker felaktigt i VBR-mp3 och att Xing-tabellen är för grov för långa filer.
- Praktisk åtgärd (föreslås, ej prövad): mät sökfelet på en av era egna mp3-filer (sök till en känd tid, läs `time-pos` och lyssna), och lägg i förbehandlingen en omkodning till CBR-mp3, m4a eller wav/flac för granskningskopian. Tidsstämplarna från WhisperX gäller det ljud som transkriberades; om omkodning görs ska den ske före transkriberingen, annars kan en förskjutning uppstå.

Styrning från Lua i Neovim:
- `vim.uv.new_pipe(false)`, `pipe:connect(path, cb)`, `pipe:write(json .. "\n")` och `pipe:read_start(cb)` fungerar för Unix-socket (mpv-diskussionen #14819 visar detta mönster). I samma tråd stänger exemplet skrivsidan med `pipe:shutdown()` innan läsning, vilket gör att anslutningen inte är en dubbelriktad session; för en persistent anslutning ska man inte anropa `shutdown`. Orsaken till att svaren inte lästes i den tråden är inte klarlagd (`[ej verifierat]`), men hållningen "en anslutning, läs kontinuerligt, bufferta rader" är den som stämmer med mpv-dokumentationen.
- Läsar-callbacken körs i libuv-loopen, där man inte får anropa det mesta i Neovims API direkt. Använd `vim.schedule` eller `vim.schedule_wrap` för allt som rör buffertar, markör eller meddelanden.
- Data kommer i godtyckliga bitar: bufferta och dela på `\n` innan JSON avkodas.
- `jobstart({"socat","-","UNIX-CONNECT:/tmp/x.sock"})` fungerar som ett alternativ (stdout via `on_stdout`, kommandon via `chansend`), men tillför ett beroende; `nc -U` finns redan på macOS. Min bedömning är att `vim.uv` direkt är enklare och robustare, men det är en bedömning, inte en mätning.
- Markören som följer uppspelningen: observera `time-pos` (mpv skickar `property-change` ungefär vid varje bildruta/ljudblock, så tunna ut: uppdatera bara när raden ändras) och slå upp rad via binärsökning över en tidstabell byggd vid inläsning och uppdaterad vid `TextChanged`. Det ger även möjlighet till en extmark/highlight på aktuell rad utan att flytta markören.
- Hastighet i procent: mpv:s egenskap `speed` är en faktor (1.0), och `--audio-pitch-correction` är på som standard (scaletempo2 sätts in över normal hastighet, enligt manualen). Att den faktiska hastigheten kan avvika från den önskade sägs i manualen.

## 6. Rekommendation

Bygg själv, i liten skala, som Neovim-plugin i Lua (Neovide använder samma Neovim, så det är samma kod). Skäl:
1. Inget befintligt plugin täcker procenthastighet, ±3 s med exakt sökning, auto-paus/rewind och synk av markör; `transcribe.nvim` är övergiven och kräver Python-remote-plugin, `transcript-audio-controller` är ny, utan licens och har fasta stegstorlekar (5/10/30 s).
2. `tsv_edl.vim` är aktivt men GPL-3.0, Vim-skript och bygger på socat och engångsanslutningar; att forka det betyder att ärva ett annat dataformat (EDL/TSV) för små vinster.
3. Kärnan är liten: en persistent `vim.uv`-anslutning, en radparser för `[mm:ss.cc]`, några tangentmappningar och en timer. Det är rimligare att skriva det än att anpassa ett främmande plugin.

Att låna (idéer, inte kod, med tanke på GPL/ingen licens):
- Från subed: persistent anslutning med `observe_property time-pos`; två separata synkväxlar (spelare till markör, markör till spelare); auto-paus vid skrivning med fördröjd återstart och skillnad mellan automatisk och manuell paus; loopmarginal före/efter; socket per buffert/fil; återförsök vid anslutning.
- Från oTranscribe: rewind vid återstart (1,5 s där; gör det inställbart, till exempel 1–3 s), hastighetssteg och gränser (0,5–2 där).
- Från tsv_edl.vim: skriv mpv:s aktuella tid in som tidsstämpel i raden; "spela raden och stoppa vid slutet"; återanvänd en redan körande mpv.
- Från Aegisub/Subtitle Edit: "spela fönster runt raden" (före/efter).
- Från Transcribe!: ditt tangentschema (Alt/Shift-kombinationer, 70/100/140 % och ±3 %) bör vara data, en tabell i `setup()`, så att samma tabell kan återanvändas i TUI och webb.

Föreslagen ordning (avvägd mot "mätning före dom"): (1) installera mpv och mät sökfelet i era mp3-filer, med och utan `usetoc`, med `relative+exact`; (2) bygg IPC-lagret och radparsern; (3) lägg till auto-paus/rewind; (4) markör som följer ljudet; (5) först därefter TUI eller webb, som delar IPC-protokoll och tangenttabell. För webbgränssnittet är oTranscribe (MIT) och Audapolis/transcribee (AGPL-3.0, vilket ställer krav om kod återanvänds) de närmaste förebilderna, men webben kan inte styra en lokal mpv utan en liten brygga; en HTML5-ljudspelare med samma tangenttabell är enklare.

Öppna punkter som kräver beslut eller mer undersökning: hur Sunet Scribes editor beter sig (kräver inloggning), om noScribe-editorn har användbara genvägar (kräver att köra den), och om globala tangenter utanför editorn (Hammerspoon/skhd) är önskvärda.
