FROM python:3.11-slim
RUN apt-get -o Acquire::Retries=1 update && apt-get install -y --no-install-recommends xvfb xauth python3-tk python3-pil python3-xlib fonts-dejavu-core openbox mousepad dbus-x11 && rm -rf /var/lib/apt/lists/*
ENV DISPLAY=:91 HOME=/tmp/user
COPY desktop.py /opt/desktop.py
USER 65534
ENTRYPOINT ["/usr/bin/python3","-u","/opt/desktop.py"]
