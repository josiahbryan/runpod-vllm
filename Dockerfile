FROM vllm/vllm-openai:latest

# Copy entrypoint and utility scripts
COPY scripts/fix-and-serve.sh /fix-and-serve.sh
COPY scripts/vllm-wait.sh /usr/local/bin/vllm-wait
COPY scripts/vllm-bench.sh /usr/local/bin/vllm-bench

RUN chmod +x /fix-and-serve.sh /usr/local/bin/vllm-wait /usr/local/bin/vllm-bench

ENTRYPOINT ["/fix-and-serve.sh"]
