FROM eclipse-temurin:25-jre

RUN apt-get update && apt-get install -y --no-install-recommends \
    fontconfig fonts-dejavu-core fonts-liberation && rm -rf /var/lib/apt/lists/*

WORKDIR /lsfusion
COPY build/sd62/server.jar ./server.jar
COPY build/sd62/classes/ ./classes/
RUN test -s classes/StoreTaskServiceDesk.lsf && test -s classes/storeTasks/StoreTaskBoardLib.lsf

EXPOSE 7651 7652
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -ea \
 --add-opens=java.base/java.lang=ALL-UNNAMED --add-opens=java.base/java.util=ALL-UNNAMED \
 --add-opens=java.base/java.lang.reflect=ALL-UNNAMED --add-opens=java.base/java.io=ALL-UNNAMED \
 --add-opens=java.base/java.net=ALL-UNNAMED --add-opens=java.base/java.math=ALL-UNNAMED \
 --add-opens=java.base/sun.nio.ch=ALL-UNNAMED --add-opens=java.desktop/sun.awt=ALL-UNNAMED \
 -Djava.awt.headless=true -Dfile.encoding=UTF-8 -Duser.timezone=$TZ \
 -Djava.rmi.server.hostname=server -Dlsfusion.server.devmode=false \
 -Ddb.server=$DB_SERVER -Ddb.name=$DB_NAME -Ddb.user=$DB_USER -Ddb.password=\"$DB_PASSWORD\" \
 -Drmi.port=7652 -Dhttp.port=7651 -Dlogics.topModule=StoreTaskServiceDesk \
 -cp classes:server.jar lsfusion.server.logics.BusinessLogicsBootstrap"]
