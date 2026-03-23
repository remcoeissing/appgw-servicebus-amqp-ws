using './main.bicep'

param projectName = 'sbdemo'
param sslCertificateData = readEnvironmentVariable('SSL_CERT_DATA', '')
param sslCertificatePassword = readEnvironmentVariable('SSL_CERT_PASSWORD', '')
