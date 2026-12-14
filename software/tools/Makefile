

BINS = as2650 dis2650 s19bin

.PHONY: all clean distclean
.DELETE_ON_ERROR:

all: $(BINS)

as2650: as2650.c
	cc -o as2650 as2650.c

dis2650: dis2650.c
	cc -o dis2650 dis2650.c

s19bin: s19bin.c
	cc -o s19bin s19bin.c


clean:
	rm -f *.o *.lst 

distclean: clean
	rm -f $(BINS)

