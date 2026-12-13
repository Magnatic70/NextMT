10 REM NEXTMT MISSION CONTROL - TELEMETRY (CHILD)
20 REM Parks on ch 1, logs the angle stream.
30 REM All prints AT-positioned: this task NEVER scrolls.
40 BORDER 0: PAPER 0: INK 5: BRIGHT 1: CLS
50 PRINT "TELEMETRY DOWNLINK"
60 LET k=0: LET row=3
70 REM ---- main loop ----
80 LET a=RECV 1
90 LET k=k+1
100 PRINT AT row,0;"#";k;" ANG=";a;" DEG=";INT (a*360/256);"  "
110 LET row=row+1: IF row>19 THEN LET row=3
120 GOTO 80
