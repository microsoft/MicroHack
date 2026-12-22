targetScope = 'resourceGroup'

@minLength(1)
@maxLength(20)
param environmentName string

param location string = resourceGroup().location

param repoBaseURL string = 'https://raw.githubusercontent.com/microsoft/MicroHack/main/03-Azure/01-02%20Data/02-SQL_Modernization/labautomation'

param adminUsername string
@secure()
param adminPassword string

param sqlMiAdminUsername string
@secure()
param sqlMiAdminPassword string

param vnetAddressPrefix string = '10.0.0.0/16'
param managedInstanceSubnetPrefix string = '10.0.1.0/24'
param managementSubnetPrefix string = '10.0.2.0/24'
param teamSubnetPrefix string = '10.0.3.0/24'
param bastionSubnetPrefix string = '10.0.4.0/24'
param PrivateEndpointsSubnetPrefix string = '10.0.5.0/24'

param modernSQLName string

param modernSqlVmSize string = 'Standard_D2s_v5'

param managedInstanceVCores int = 8
param managedInstanceStorageGB int = 256

param tags object = {
  workload: 'SQL Modernization MicroHack'
  environment: environmentName
  managedBy: 'azd-bicep'
}

var suffix = uniqueString(
  subscription().subscriptionId,
  environmentName,
  location
)

var vnetName = 'SQLHACK-SHARED-VNET'
var managedInstanceName = 'sqlmi-${environmentName}-${suffix}'

var storageAccountName = take(
  toLower(
    replace(
      'sqlhack${environmentName}${suffix}',
      '-',
      ''
    )
  ),
  24
)

module network 'modules/network.bicep' = {
  name: 'network'
  params: {
    location: location
    vnetName: vnetName
    vnetAddressPrefix: vnetAddressPrefix
    managedInstanceSubnetPrefix: managedInstanceSubnetPrefix
    managementSubnetPrefix: managementSubnetPrefix
    teamSubnetPrefix: teamSubnetPrefix
    bastionSubnetPrefix: bastionSubnetPrefix
    PrivateEndpointsSubnetPrefix: PrivateEndpointsSubnetPrefix
    tags: tags
  }
}

module bastion 'modules/bastion.bicep' = {
  name: 'bastion'
  params: {
    location: location
    bastionName: 'bas-${environmentName}'
    bastionSubnetId: network.outputs.bastionSubnetId
    tags: tags
  }
}

module logAnalytics 'modules/loganalytics.bicep' = {
  name: 'loganalytics'
  params: {
    location: location
    workspaceName: 'sqlhack-loganalytics'
    retentionInDays: 30
  }
}

module modernSqlVm 'modules/sql2022-vm.bicep' = {
  name: '${modernSQLName}-vm'
  params: {
    location: location
    vmName: modernSQLName
    subnetId: network.outputs.managementSubnetId
    privateIPAddress: '10.0.2.6'
    vmSize: modernSqlVmSize
    adminUsername: adminUsername
    adminPassword: adminPassword
    sqlMiAdminUsername: sqlMiAdminUsername
    sqlMiAdminPassword: sqlMiAdminPassword
    tags: tags
  }
}

module managedInstance 'modules/managed-instance.bicep' = {
  name: 'managed-instance'
  params: {
    location: location
    managedInstanceName: managedInstanceName
    subnetId: network.outputs.managedInstanceSubnetId
    privateEndpointName: '${managedInstanceName}-pe'
    privateEndpointSubnetId: network.outputs.PrivateEndpointsSubnetId
    vnetId: network.outputs.vnetId
    administratorLogin: sqlMiAdminUsername
    administratorLoginPassword: sqlMiAdminPassword
    vCores: managedInstanceVCores
    storageSizeInGB: managedInstanceStorageGB
    tags: tags
  }
}

module storage 'modules/storage.bicep' = {
  name: 'storage'
  params: {
    location: location
    storageAccountName: storageAccountName
    privateEndpointName: '${storageAccountName}-pe'
    privateEndpointSubnetId: network.outputs.PrivateEndpointsSubnetId
    vnetId: network.outputs.vnetId
    tags: tags
  }
}

module storage_rbac 'modules/storage-rbac.bicep' = {
  name: 'storage_rbac'
  params: {
    storageAccountName: storage.outputs.storageAccountName
    sqlmiPrincipalId: managedInstance.outputs.sqlmiPrincipalId
    backupUploaderPrincipalId: modernSqlVm.outputs.principalId
  }
}

module modernSqlVm_cse 'modules/sql2022-vm-cse.bicep' = {
  name: 'modern-sql-vm_cse'
  dependsOn: [
    modernSqlVm
  ]
  params: {
    location: location
    vmName: modernSQLName
    adminUsername: adminUsername
    adminPassword: adminPassword
    sqlMiAdminUsername: sqlMiAdminUsername
    sqlMiAdminPassword: sqlMiAdminPassword
    repoBaseURL: repoBaseURL
  }
}

output AZURE_RESOURCE_GROUP string = resourceGroup().name
output AZURE_LOCATION string = location

output AZURE_STORAGE_ACCOUNT_NAME string = storage.outputs.storageAccountName

output SQL_MI_NAME string = managedInstance.outputs.managedInstanceName

output SQL_MI_FQDN string = managedInstance.outputs.fullyQualifiedDomainName

output MODERN_SQL_VM_NAME string = modernSqlVm.outputs.vmName

output BASTION_NAME string = bastion.outputs.bastionName
