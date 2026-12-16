# Axiomatics ADS for the demo, from your own ADS jar (26.1 or later: it includes the JWT, HTTP and
# JSON attribute connectors the domain uses). The licence is mounted at run time, not copied in.
FROM eclipse-temurin:21-jre
WORKDIR /opt/ads
COPY access-decision-service.jar deployment.yaml domain.yaml ./
RUN useradd --system --uid 10001 ads
USER ads
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "access-decision-service.jar"]
