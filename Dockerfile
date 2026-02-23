FROM vllm/vllm-openai:latest

# Flask for the maintenance API
RUN rm -rf /usr/lib/python3/dist-packages/blinker* && \
    pip install --no-cache-dir flask

# Copy entrypoint and utility scripts
COPY scripts/fix-and-serve.sh /fix-and-serve.sh
COPY scripts/vllm-wait.sh /usr/local/bin/vllm-wait
COPY scripts/vllm-bench.sh /usr/local/bin/vllm-bench
COPY scripts/maintenance-api.py /usr/local/bin/maintenance-api

RUN chmod +x /fix-and-serve.sh /usr/local/bin/vllm-wait /usr/local/bin/vllm-bench /usr/local/bin/maintenance-api

# vLLM on 8000, maintenance API on 8001
EXPOSE 8000 8001

ENTRYPOINT ["/fix-and-serve.sh"]
