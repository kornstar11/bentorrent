FROM python:3.12-alpine
COPY tracker.py /tracker.py
EXPOSE 6969
HEALTHCHECK --interval=2s --timeout=2s --retries=150 \
  CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:6969/health').status==200 else 1)"
CMD ["python", "-u", "/tracker.py"]
