"""dense.py <tree>: the rare code lies apart from the code of each request"""
import pathlib, subprocess, sys
patch = pathlib.Path(__file__).with_suffix(".patch")
subprocess.run(["patch", "-p1", "-d", sys.argv[1], "-i", str(patch.resolve())], check=True)
