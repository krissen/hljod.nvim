# Körbar mock: hljod-layouten i Neovide

Detta är den körbara mocken från grind B (ORDER 5): den öppnar den godkända layouten med editorvågform, aktuell-rad-markering, loopläge och mini.diff-overlay, byggd på pluginets egen kod och med påhittad testdata. Inga riktiga inspelningar används.

## Starta i Neovide (huvudvägen)

Öppna Neovide i repots rot och kör sedan kommandot `:luafile docs/mock/run.lua` i Neovide; från en terminal i repots rot är motsvarande start `neovide .` och därefter samma `:luafile`.

## Starta i terminal-nvim

Kör `nvim -l docs/mock/run.lua` från repots rot; layouten öppnas i terminalfönstret och tangentförvalet blir då terminaluppsättningen (`<leader>a…`).

## Vad som händer

Skriptet genererar vid behov ljud med ffmpeg till `./.grunt-tmp/mock/mock.mp3` (sinus med pulser och pauser, 72 sekunder), skriver en påhittad korrfil (`mock_korr.txt`, åtta segment) och maskinversion (`mock.srt`, med tre avvikande ordval mot korrfilen), sätter upp mini.diff (om det finns installerat) och hljod.nvim, öppnar korrfilen, startar uppspelningen från början och slår om autoplay: efter cirka 4 sekunder växlar den till loopläge, så att markören hamnar på den hörda raden, ljudet spolar tillbaka 20 sekunder och loopar 30 sekunder, och mini.diff-overlayen visar maskintexten mot rättelsen på den raden.

Prova tangenten för paus (`Cmd+Shift+Space` i Neovide, `<leader>a<Space>` i terminalen), sökning ±3 s (`Cmd+Shift+Vänster/Höger` respektive `<leader>a<Vänster/Höger>`), loopväxeln (`Cmd+Shift+B` respektive `<leader>al`), loopflytt (`Cmd+Shift+H/L` respektive `<leader>a</>`) och markörföljets växell (`Cmd+Shift+F` respektive `<leader>af`); avsluta med `:HljodStop` och `:qa!`.

## Kontrollkörning utan ljud och fönster

Miljövariabeln `HLJOD_MOCK_CHECK=1` kör samma förlopp tyst (`--ao=null --vo=null`) och avslutar av sig själv med utskriften `MOCK_CHECK_OK` när uppspelning, loopväxling och overlay verifierats; kommando från repots rot: `HLJOD_MOCK_CHECK=1 nvim --headless -u NONE -c "luafile docs/mock/run.lua"`. Variabeln `HLJOD_MOCK_SILENT=1` ger tyst uppspelning även i interaktivt läge.
