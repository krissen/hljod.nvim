# Körbar mock: hljod-layouten i Neovide

Detta är den körbara mocken från grind B (ORDER 5): den öppnar den godkända layouten med editorvågform, aktuell-rad-markering, loopläge och mini.diff-overlay, byggd på pluginets egen kod och med påhittad testdata. Inga riktiga inspelningar används.

## Starta i Neovide (huvudvägen)

Öppna Neovide i repots rot och kör sedan kommandot `:luafile docs/mock/run.lua` i Neovide; från en terminal i repots rot är motsvarande start `neovide .` och därefter samma `:luafile`.

## Starta i terminal-nvim

Kör `nvim -l docs/mock/run.lua` från repots rot; layouten öppnas i terminalfönstret med samma prefixschema (`§` som i Neovide).

## Vad som händer

Skriptet kopierar talfixturen från `tests/fixtures/samtal/` (syntetiskt macOS `say`-tal med rösterna Klara och Oskar, 63 sekunder, aldrig en riktig inspelning — proveniens i fixturkatalogens `meta.yaml`) till `./.grunt-tmp/mock/samtal.mp3` med `samtal.srt` som maskinversion och `samtal_korr.txt` som korrfil, sätter upp mini.diff (om det finns installerat) och hljod.nvim, öppnar korrfilen, startar uppspelningen från början och slår om autoplay: efter cirka 4 sekunder växlar den till loopläge, så att markören hamnar på den hörda raden, ljudet spolar tillbaka 20 sekunder och loopar 30 sekunder, och mini.diff-overlayen visar maskintexten mot bufferten på den raden — rätta gärna maskinens verkliga fel där själv (de försvinner nästa körning, eftersom mocken kopierar fixturen på nytt).

Prova tangenterna efter prefixet `§` (samma schema i Neovide och terminal, bara normalläge): `§␣` (mellanslagstangenten) paus/spela, `§h`/`§l` ∓3 s, `§b` loopväxel, `§k`,`§j` flytta spannet, `§f` markörfölje, `§r` från start, `§s` stopp, `§.` hjälp med hela tabellen; avsluta med `:HljodStop` och `:qa!`. Om du har bytt prefix i setup() (t.ex. till `'` eller `<leader>h`) gäller i stället det prefixet — hjälptexten i mocken visar alltid det aktiva prefixet.

## Kontrollkörning utan ljud och fönster

Miljövariabeln `HLJOD_MOCK_CHECK=1` kör samma förlopp tyst (`--ao=null --vo=null`) och avslutar av sig själv med utskriften `MOCK_CHECK_OK` när uppspelning, loopväxling och overlay verifierats; kommando från repots rot: `HLJOD_MOCK_CHECK=1 nvim --headless -u NONE -c "luafile docs/mock/run.lua"`. Variabeln `HLJOD_MOCK_SILENT=1` ger tyst uppspelning även i interaktivt läge.
