"""pad.py <tree> <bytes>: moves the code of the program by so many bytes, and changes nothing else"""
import sys
p = sys.argv[1] + "/bench/competitors/trompa/client.zig"
s = open(p).read()
open(p, "w").write(s + '\ncomptime {\n    asm (".text\\n.zero ' + sys.argv[2] + '\\n");\n}\n')
