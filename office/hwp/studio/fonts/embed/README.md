# fonts/embed

나눔고딕 (Regular, Bold) as WOFF2 whose `glyf`/`loca` tables are stored untransformed, made from the files one
folder up with fontTools (`woff2.compress(..., transform_tables=set())`). The PDF editor embeds them when it puts
Korean text into a PDF (shim/runtime/font-files.ts): its WOFF2 reader keeps only untransformed tables, and a font
without `glyf` cannot be embedded. Same fonts and licence as the originals (SIL Open Font License 1.1, ../licenses).
