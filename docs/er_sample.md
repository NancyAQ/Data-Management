# Entity resolution: precision sample

Recall cannot be measured without a ground truth, but precision can be estimated by checking a sample of the
pairs decided `match` by hand (Lecture 7: false positives vs. false negatives).

**Sample:** 50 matched pairs, chosen pseudo-randomly but reproducibly (ordered by `(a_id * 7919) % 100003`), from
`stg_athlete_match` after a full pipeline run:

```sql
SELECT m.a_id, m.b_id, m.pass, m.jaccard, m.edit_distance, na.name, nb.name, pa.birth_year, pb.birth_year, ...
FROM stg_athlete_match m
JOIN stg_athlete_profile pa ON pa.source = 'A' AND pa.athlete_key = m.a_id
JOIN stg_athlete_profile pb ON pb.source = 'B' AND pb.athlete_key = m.b_id
JOIN stg_name_norm na ON na.source = 'A' AND na.athlete_key = m.a_id
JOIN stg_name_norm nb ON nb.source = 'B' AND nb.athlete_key = m.b_id
WHERE m.decision = 'match'
ORDER BY (m.a_id * 7919) % 100003
LIMIT 50;
```

Birth year in A is `year - age` (can be one year too high), in B it comes from the birth date. "Same event" /
"same Games+NOC" are the two kinds of evidence used in the decision.

| # | A id | B id | pass | Jaccard | edit dist. | name in A | name in B | birth A | birth B | NOC A | NOC B | same event | same Games+NOC |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 100003 | 109762 | 2 | 1.0 | 0 | Diana Rennik | Diana Rennik | 1986 | 1985 | EST | EST | yes | yes |
| 2 | 47318 | 58288 | 1 | 1.0 | 0 | Martin Heinze | Martin Heinze | 1939 | 1939 | GER,GDR | GER,GDR | yes | yes |
| 3 | 94636 | 114389 | 1 | 0.67 | 5 | Diana Lynn Pickler | Diana Pickler | 1984 | 1983 | USA | USA | yes | yes |
| 4 | 41951 | 58357 | 1 | 1.0 | 0 | Roger Gner | Roger Gößner | 1965 | 1964 | FRG | FRG | yes | yes |
| 5 | 89269 | 131648 | 1 | 1.0 | 0 | Mary Opeloge | Mary Opeloge | 1992 | 1992 | SAM | SAM | yes | yes |
| 6 | 36584 | 19858 | 1 | 0.63 | 4 | Kylie Ann Foy | Kylie Foy | 1972 | 1971 | NZL | NZL | yes | yes |
| 7 | 83902 | 95680 | 1 | 0.52 | 9 | Mika Kristian Myllyl | Mika Myllylä | 1970 | 1969 | FIN | FIN | yes | yes |
| 8 | 31217 | 86949 | 1 | 0.67 | 4 | Jos Luis Ebatela Nvo | José Luis Ebatela | 1973 | 1972 | GEQ | GEQ | yes | yes |
| 9 | 78535 | 70406 | 1 | 1.0 | 0 | Hagen Melzer | Hagen Melzer | 1959 | 1959 | GDR,GER | GDR,GER | yes | yes |
| 10 | 25850 | 23148 | 1 | 0.68 | 9 | Jos d'Argent de Albuquerque | José de Albuquerque | 1935 | 1935 | POR | POR | yes | yes |
| 11 | 73168 | 12351 | 2 | 0.52 | 8 | Jos Madariaga Micheli | José Madariaga | 1968 | 1968 | MEX | MEX | no | yes |
| 12 | 20483 | 128401 | 2 | 0.6 | 11 | Anna Andreyevna Chernova | Anna Chernova | 1993 | 1992 | RUS | RUS | yes | yes |
| 13 | 120486 | 98281 | 1 | 0.64 | 7 | Paavo Juhani Tirkkonen | Paavo Tirkkonen | 1948 | 1947 | FIN | FIN | yes | yes |
| 14 | 67801 | 4378 | 1 | 1.0 | 0 | Lee Chang-Gil | Lee Chang-Gil | 1949 | 1949 | KOR | KOR | yes | yes |
| 15 | 15116 | 3688 | 1 | 1.0 | 0 | Alhassan Brimah | Alhassan Brimah | 1938 | 1937 | GHA | GHA | yes | yes |
| 16 | 115119 | 103684 | 2 | 1.0 | 0 | Ivan Stevi | Ivan Stević | 1980 | 1980 | SCG,SRB | SCG,SRB | yes | yes |
| 17 | 62434 | 101176 | 1 | 1.0 | 0 | Kong Yingchao | Kong Yingchao | 1983 | 1982 | CHN | CHN | yes | yes |
| 18 | 9749 | 124381 | 1 | 0.56 | 7 | Dailn Belmonte Torres | Dailín Belmonte | 1986 | 1985 | CUB | CUB | yes | yes |
| 19 | 109752 | 97493 | 1 | 0.5 | 12 | Boris Arsenyevich Shilkov | Boris Shilkov | 1928 | 1927 | URS | URS | yes | yes |
| 20 | 57067 | 73833 | 1 | 0.67 | 3 | Hendrik "Henk" Kamerbeek | Henk Kamerbeek | 1894 | 1893 | NED | NED | yes | yes |
| 21 | 4382 | 10119 | 2 | 1.0 | 0 | Anisi | Anisi | 1969 | 1969 | INA | INA | yes | yes |
| 22 | 104385 | 71448 | 1 | 0.68 | 6 | Gopal Singh Saini | Gopal Saini | 1954 | 1954 | IND | IND | yes | yes |
| 23 | 51700 | 62434 | 1 | 1.0 | 0 | Vladimir Ignatenko | Vladimir Ignatenko | 1953 | 1953 | URS | URS | yes | yes |
| 24 | 99018 | 46302 | 1 | 1.0 | 0 | Karen Maud Rasmussen (-Pedersen) | Karen Maud Rasmussen | 1907 | 1906 | DEN | DEN | yes | yes |
| 25 | 93651 | 96344 | 1 | 0.65 | 5 | Leif Hkan Persson | Leif Persson | 1969 | 1968 | SWE | SWE | yes | yes |
| 26 | 40966 | 12027 | 1 | 1.0 | 0 | Herv Godignon | Hervé Godignon | 1952 | 1952 | FRA | FRA | no | yes |
| 27 | 88284 | 76343 | 1 | 0.45 | 16 | Patrik Jean Bernadotte Ohlsson | Patrik Ohlsson | 1890 | 1889 | SWE | SWE | yes | yes |
| 28 | 35599 | 39076 | 1 | 1.0 | 0 | ke Fiskerstrand | Åke Fiskerstrand | 1948 | 1948 | NOR | NOR | yes | yes |
| 29 | 82917 | 55848 | 1 | 1.0 | 0 | Eugen Mhlberger | Eugen Mühlberger | 1903 | 1902 | GER | GER | yes | yes |
| 30 | 30232 | 129357 | 2 | 0.25 | 10 | Mariana Rog Duarte | Mari Rogê | 1997 | 1996 | BRA | BRA | yes | yes |
| 31 | 130235 | 93003 | 2 | 1.0 | 0 | Robert Wieland | Robert Wieland | 1974 | 1974 | AUS | AUS | yes | yes |
| 32 | 77550 | 82743 | 1 | 1.0 | 0 | Sonya McGinn | Sonya McGinn | 1974 | 1973 | IRL | IRL | yes | yes |
| 33 | 24865 | 14052 | 1 | 1.0 | 0 | Geir Dahlen | Geir Dahlen | 1960 | 1960 | NOR | NOR | yes | yes |
| 34 | 124868 | 13254 | 1 | 0.58 | 10 | Theodora Maria "Thea" van Rijnsoever | Thea van Rijnsoever | 1957 | 1956 | NED | NED | yes | yes |
| 35 | 72183 | 5087 | 1 | 1.0 | 0 | Boris Lukik | Boris Lukášik | 1935 | 1935 | TCH | TCH | yes | yes |
| 36 | 19498 | 27037 | 1 | 1.0 | 0 | Cha Jong-Sok | Cha Jong-Sok | 1950 | 1949 | PRK | PRK | yes | yes |
| 37 | 119501 | 105548 | 1 | 0.52 | 3 | Eleftherios "Lefteris" Thanopoulos | Lefteris Thanopoulos | 1975 | 1975 | GRE | GRE | no | yes |
| 38 | 66816 | 41783 | 1 | 0.44 | 17 | Laurits Teodor Christian Larsen | Laurits Larsen | 1872 | 1872 | DEN | DEN | yes | yes |
| 39 | 14131 | 45915 | 1 | 0.48 | 10 | Frederick Munroe Bourne | Munroe Bourne | 1910 | 1910 | CAN | CAN | yes | yes |
| 40 | 114134 | 3500 | 2 | 0.44 | 8 | William Joseph "Willie" Stack | Willie Stack | 1936 | 1936 | GBR | GBR | yes | yes |
| 41 | 61449 | 88056 | 1 | 1.0 | 0 | Gnther Knauss | Günther Knauss | 1944 | 1943 | FRG | FRG | yes | yes |
| 42 | 8764 | 130313 | 1 | 1.0 | 0 | Jackie Baumann | Jackie Baumann | 1996 | 1995 | GER | GER | yes | yes |
| 43 | 56082 | 110297 | 1 | 1.0 | 0 | Dan Joye | Dan Joye | 1986 | 1985 | USA | USA | no | yes |
| 44 | 3397 | 61158 | 1 | 1.0 | 0 | Karl-Robert Ameln | Karl-Robert Ameln | 1920 | 1919 | SWE | SWE | yes | yes |
| 45 | 50715 | 41976 | 1 | 0.33 | 10 | Konrad Walentin "Konni" Huber | Konni Huber | 1893 | 1892 | FIN | FIN | yes | yes |
| 46 | 98033 | 131604 | 1 | 0.68 | 10 | Yekaterina Borisovna Rabaya | Yekaterina Rabaya | 1994 | 1993 | RUS | RUS | yes | yes |
| 47 | 45348 | 124182 | 1 | 0.65 | 6 | Bianca Maree Hammett | Bianca Hammett | 1991 | 1990 | AUS | AUS | yes | yes |
| 48 | 92666 | 16054 | 2 | 0.59 | 7 | Per Johnny Pedersen | Per Pedersen | 1964 | 1964 | DEN | DEN | yes | yes |
| 49 | 39981 | 123469 | 1 | 1.0 | 0 | Andrei Gheorghe | Andrei Gheorghe | 1988 | 1987 | GUA | GUA | yes | yes |
| 50 | 87299 | 45850 | 1 | 1.0 | 0 | Andrea Nugent | Andrea Nugent | 1969 | 1968 | CAN | CAN | yes | yes |

## Result of the manual check

- 49 of 50 pairs are clearly the same person: same NOC, birth years at most one year apart, and the names differ
  only in the ways the profiling found — Source A has full names with middle names (`Diana Lynn Pickler` /
  `Diana Pickler`), nicknames (`Hendrik "Henk" Kamerbeek` / `Henk Kamerbeek`), and no non-ASCII letters
  (`Roger Gner` / `Roger Gößner`).
- 1 pair is plausible but rests on weak name evidence: #30 `Mariana Rog Duarte` / `Mari Rogê` (Jaccard exactly at
  the 0.25 threshold; same event, Games, NOC and birth year ±1).
- Estimated precision: 49/50 to 50/50 (98–100 %).

Notice how badly the edit distance of the whole names separates matches from non-matches: true matches here have
distances up to 17 (`laurits teodor christian larsen` / `laurits larsen`), because A adds middle names. This is why
step 2 compares word by word instead.
