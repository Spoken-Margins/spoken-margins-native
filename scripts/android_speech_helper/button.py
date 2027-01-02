"""Reads a uiautomator dump on stdin and prints "x y" of a button that says Download, or nothing."""
import re
import sys
import xml.etree.ElementTree as ET

try:
    nodes = ET.fromstring(sys.stdin.read()).iter("node")
    for node in nodes:
        if re.fullmatch(r"(?i)download( now)?|ok", node.get("text", "")):
            left, top, right, bottom = map(int, re.findall(r"\d+", node.get("bounds")))
            print((left + right) // 2, (top + bottom) // 2)
            break
except ET.ParseError:
    pass
