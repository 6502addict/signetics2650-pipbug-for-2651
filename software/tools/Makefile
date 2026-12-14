

BINS = ~/bin/as2650 ~/bin/dis2650 ~/bin/s19bin

.PHONY: all clean distclean
.DELETE_ON_ERROR:

all: $(BINS)

~/bin/as2650: as2650.c
	cc -o ~/bin/as2650 as2650.c

~/bin/dis2650: dis2650.c
	cc -o ~/bin/dis2650 dis2650.c

~/bin/s19bin: s19bin.c
	cc -o ~/bin/s19bin s19bin.c


clean:
	rm -f *.o *.lst 

distclean: clean
	rm -f $(BINS)

