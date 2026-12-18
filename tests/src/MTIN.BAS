10 REM MTIN - LOAD target: prints and posts a non-blocking marker on ch0
20 PRINT "LOAD-IN-OK"
30 POKE 23296,0: POKE 23297,7: POKE 23298,0: POKE 23299,0: LET r=USR 1324
40 PRINT "MTIN DONE r=";r
