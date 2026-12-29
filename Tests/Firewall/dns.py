#!/usr/bin/env python3
"""A DNS service on this Mac, like the one a local ad blocker runs. Answers every question with 1.0.0.1, from "cache"."""
import socket

server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
server.bind(("127.0.0.1", 53))
while True:
    question, client = server.recvfrom(512)
    end = question.index(b"\0", 12) + 5  # name, type and class
    record = b"\xc0\x0c\0\1\0\1\0\0\0\x3c\0\4" + bytes([1, 0, 0, 1])
    server.sendto(question[:2] + b"\x81\x80\0\1\0\1\0\0\0\0" + question[12:end] + record, client)
