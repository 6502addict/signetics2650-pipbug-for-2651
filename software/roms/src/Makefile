
AS2650 = as2650
S19BIN = s19bin

BINS = ../pipbug.bin ../pipbug2651.bin

.PHONY: all clean distclean
.DELETE_ON_ERROR:

all: $(BINS)

# 2650
../pipbug.bin: pipbug.asm
	$(AS2650) -l pipbug.lst -o $@ -b 0 -e 3ff pipbug.asm

../pipbug2651.bin: pipbug2651.asm
	$(AS2650) -l pipbug2651.lst -o $@ -b 0 -e 3ff pipbug2651.asm


clean:
	rm -f *.o *.lst 

distclean: clean
	rm -f $(BINS)

