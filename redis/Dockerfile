# Two Redis processes in one private service, matching Frappe's layout:
#   6379 = cache  (LRU eviction, no persistence)
#   6380 = queue  (no eviction; RQ jobs + socket.io pub/sub)
# Both require REDIS_PASSWORD and are reachable only on Render's private network.
FROM redis:7.2-alpine
COPY start.sh /usr/local/bin/start-redis.sh
RUN chmod 755 /usr/local/bin/start-redis.sh
EXPOSE 6379 6380
CMD ["/usr/local/bin/start-redis.sh"]
