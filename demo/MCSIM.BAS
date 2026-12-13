10 REM NEXTMT MISSION CONTROL - SIMULATOR (CHILD)
20 REM Parks on ch 3 (orders), bursts the angle 0-255
30 REM on ch 1 to the audience mask, reports the last
40 REM angle on ch 0 to mission control.
50 BORDER 0: PAPER 0: INK 4: BRIGHT 1: CLS
60 PRINT "SIMULATOR ONLINE"
70 PRINT AT 3,0;"PARKED - AWAITING ORDERS"
80 LET tmask=RECV 3
90 PRINT AT 3,0;"AUDIENCE MASK=";tmask;"    "
100 LET a=0
110 REM ---- park for the next order ----
120 PRINT AT 3,0;"PARKED - AWAITING ORDERS "
130 LET p=RECV 3
140 PRINT AT 1,0;"PHASE ";p;"     "
150 LET st=2*p
160 FOR i=1 TO 40
170 LET a=a+st: IF a>255 THEN LET a=a-256
180 SEND 1,a,tmask
190 PRINT AT 3,0;"TICK ";i;"  ANGLE ";a;"  "
200 NEXT i
210 SEND 0,a,1
220 GOTO 120
