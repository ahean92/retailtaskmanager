FROM tomcat:9.0-jre21-temurin

COPY client/ROOT.xml /usr/local/tomcat/conf/Catalina/localhost/ROOT.xml
COPY build/sd62/62.war /usr/local/tomcat/webapps/ROOT.war

EXPOSE 8080
