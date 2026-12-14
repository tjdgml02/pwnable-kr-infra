# Python category (representative). PID 1 is the Python service itself.
FROM python:3.12-alpine
RUN adduser -D -u 1002 pyecho
COPY server.py /srv/server.py
COPY flag /home/pyecho/flag
RUN chown root:pyecho /home/pyecho/flag && chmod 440 /home/pyecho/flag
USER pyecho
EXPOSE 10002
CMD ["python3", "-u", "/srv/server.py"]
