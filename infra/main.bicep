targetScope = 'resourceGroup'

@description('Explicit receiving-team-approved Azure location; no default region.')
@minLength(1)
param location string

@description('Two to six lowercase alphanumeric characters; validated by Test-Templates.ps1.')
@minLength(2)
@maxLength(6)
param prefix string

@description('Two or three lowercase alphanumeric characters identifying this environment.')
@minLength(2)
@maxLength(3)
param environmentName string

param tags object
param vnetCidr string
param acaSubnetCidr string
param privateEndpointSubnetCidr string
param acaZoneRedundant bool

@allowed(['Basic', 'Standard', 'Premium'])
param acrSku string

@description('Requires Premium when true; no registry replication is implied.')
param acrZoneRedundant bool

@minValue(30)
@maxValue(730)
param logRetentionDays int

@allowed([30, 60, 90, 120, 180, 270, 365, 550, 730])
param applicationInsightsRetentionDays int

@allowed(['Standard_LRS', 'Standard_ZRS', 'Standard_GRS', 'Standard_GZRS'])
param keyRingStorageSku string

@minValue(1)
@maxValue(365)
param blobSoftDeleteDays int

@minValue(7)
@maxValue(90)
param vaultSoftDeleteDays int

@minValue(28)
@description('Owner-bootstrap key rotation period; emitted as a bootstrap input, not applied by ARM.')
param wrappingKeyRotationDays int

@minValue(28)
@description('Owner-bootstrap key expiry policy; retain historical versions needed for decryption.')
param wrappingKeyExpiryDays int

@allowed([2048, 3072, 4096])
@description('RSA wrapping-key size for the separate private-network bootstrap step.')
param wrappingKeySize int

@minLength(1)
param sqlAdminName string

@minLength(36)
@maxLength(36)
param sqlAdminObjectId string

@description('Entra administrator kind; runtime identity must not be used as administrator.')
@allowed(['Group', 'User'])
param sqlAdminPrincipalType string

@minLength(1)
@maxLength(128)
param databaseName string

@allowed([2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 32, 40, 64, 80])
param sqlMaxVcores int

@allowed(['0.5', '0.75', '1', '1.25', '1.5', '2', '3', '4', '6', '8', '10', '12', '16', '20', '24', '32', '40'])
param sqlMinVcores string

@minValue(1)
@maxValue(4096)
param sqlMaxSizeGiB int

param sqlZoneRedundant bool

@allowed(['Local', 'Zone', 'Geo', 'GeoZone'])
param sqlBackupRedundancy string

@minValue(1)
@maxValue(35)
param sqlPointInTimeRetentionDays int

@description('Explicit LTR policy: ISO 8601 weekly/monthly/yearly durations and weekOfYear. Use zero durations only if the owner chooses no LTR.')
@sealed()
param sqlLongTermRetention {
  weeklyRetention: string
  monthlyRetention: string
  yearlyRetention: string
  @minValue(1)
  @maxValue(52)
  weekOfYear: int
}

@allowed([
  'Balanced_B0'
  'Balanced_B1'
  'Balanced_B3'
  'Balanced_B5'
  'Balanced_B10'
  'Balanced_B20'
  'Balanced_B50'
  'Balanced_B100'
  'Balanced_B150'
  'Balanced_B250'
  'Balanced_B350'
  'Balanced_B500'
  'Balanced_B700'
  'Balanced_B1000'
  'ComputeOptimized_X3'
  'ComputeOptimized_X5'
  'ComputeOptimized_X10'
  'ComputeOptimized_X20'
  'ComputeOptimized_X50'
  'ComputeOptimized_X100'
  'ComputeOptimized_X150'
  'ComputeOptimized_X250'
  'ComputeOptimized_X350'
  'ComputeOptimized_X500'
  'ComputeOptimized_X700'
  'FlashOptimized_A250'
  'FlashOptimized_A500'
  'FlashOptimized_A700'
  'FlashOptimized_A1000'
  'FlashOptimized_A1500'
  'FlashOptimized_A2000'
  'FlashOptimized_A4500'
  'MemoryOptimized_M10'
  'MemoryOptimized_M20'
  'MemoryOptimized_M50'
  'MemoryOptimized_M100'
  'MemoryOptimized_M150'
  'MemoryOptimized_M250'
  'MemoryOptimized_M350'
  'MemoryOptimized_M500'
  'MemoryOptimized_M700'
  'MemoryOptimized_M1000'
  'MemoryOptimized_M1500'
  'MemoryOptimized_M2000'
])
@description('TD04 (Workflow Session State): Azure Managed Redis SKU, explicit per this template\'s no-silent-defaults policy. The exact throughput/CPU/RAM requirement was not known at authoring time; \'Balanced_B0\' (the smallest, lowest-cost Balanced tier) is the recommended minimum-viable starting point for a session-state cache (see infra/README.md) - size up once real load and object sizes are known. This parameter can be changed and redeployed later without recreating other resources.')
param redisSkuName string

@allowed(['Enabled', 'Disabled'])
@description('Azure Managed Redis data replication for high availability. \'Enabled\' (recommended) means a single-node failure does not force every active workflow session to re-authenticate; \'Disabled\' only for a cost-minimised non-production deployment. Ignored for non-Balanced/ComputeOptimized/FlashOptimized/MemoryOptimized SKUs.')
param redisHighAvailability string

var stem = '${prefix}-${environmentName}'
var globalStem = '${prefix}${environmentName}${uniqueString(resourceGroup().id, prefix, environmentName)}'
var keyRingContainerName = 'data-protection'
var wrappingKeyName = 'data-protection'
var applicationName = '${stem}-app'

module identity 'br/public:avm/res/managed-identity/user-assigned-identity:0.6.0' = {
  name: '${stem}-identity'
  params: {
    name: '${stem}-id'
    location: location
    tags: tags
    enableTelemetry: false
  }
}

resource acaNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: '${stem}-aca-nsg'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowPrivateHttpsIngress'
        properties: {
          priority: 200
          access: 'Allow'
          direction: 'Inbound'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationAddressPrefix: acaSubnetCidr
          destinationPortRanges: ['443', '31443']
        }
      }
    ]
  }
}

resource endpointNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: '${stem}-pe-nsg'
  location: location
  tags: tags
  properties: {
    securityRules: []
  }
}

module network 'br/public:avm/res/network/virtual-network:0.10.2' = {
  name: '${stem}-network'
  params: {
    name: '${stem}-vnet'
    location: location
    tags: tags
    enableTelemetry: false
    addressPrefixes: [vnetCidr]
    subnets: [
      {
        name: 'aca'
        addressPrefix: acaSubnetCidr
        delegation: 'Microsoft.App/environments'
        networkSecurityGroupResourceId: acaNsg.id
      }
      {
        name: 'private-endpoints'
        addressPrefix: privateEndpointSubnetCidr
        privateEndpointNetworkPolicies: 'Enabled'
        networkSecurityGroupResourceId: endpointNsg.id
      }
    ]
  }
}

module logs 'br/public:avm/res/operational-insights/workspace:0.16.1' = {
  name: '${stem}-logs'
  params: {
    name: '${stem}-logs'
    location: location
    tags: tags
    enableTelemetry: false
    skuName: 'PerGB2018'
    dataRetention: logRetentionDays
    forceCmkForQuery: false
    publicNetworkAccessForIngestion: 'Disabled'
    publicNetworkAccessForQuery: 'Disabled'
  }
}

module insights 'br/public:avm/res/insights/component:0.8.0' = {
  name: '${stem}-insights'
  params: {
    name: '${stem}-insights'
    location: location
    tags: tags
    enableTelemetry: false
    workspaceResourceId: logs.outputs.resourceId
    applicationType: 'web'
    kind: 'web'
    disableIpMasking: false
    disableLocalAuth: true
    publicNetworkAccessForIngestion: 'Disabled'
    publicNetworkAccessForQuery: 'Disabled'
    retentionInDays: applicationInsightsRetentionDays
  }
}

resource insightsScope 'Microsoft.Insights/components@2020-02-02' existing = {
  name: '${stem}-insights'
}

resource telemetryAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(insightsScope.id, resourceId('Microsoft.ManagedIdentity/userAssignedIdentities', '${stem}-id'), 'telemetry')
  scope: insightsScope
  properties: {
    principalId: identity.outputs.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '3913510d-42f4-4e42-8a64-420c390055eb')
  }
  dependsOn: [insights]
}

module registry 'br/public:avm/res/container-registry/registry:0.13.1' = {
  name: '${stem}-registry'
  params: {
    name: 'acr${globalStem}'
    location: location
    tags: tags
    enableTelemetry: false
    acrSku: acrSku
    acrAdminUserEnabled: false
    anonymousPullEnabled: false
    roleAssignmentMode: 'LegacyRegistryPermissions'
    azureADAuthenticationAsArmPolicyStatus: 'enabled'
    publicNetworkAccess: 'Disabled'
    networkRuleSetDefaultAction: 'Deny'
    zoneRedundancy: acrZoneRedundant ? 'Enabled' : 'Disabled'
    retentionPolicyStatus: 'disabled'
    exportPolicyStatus: 'enabled'
    diagnosticSettings: [
      {
        name: 'platform'
        workspaceResourceId: logs.outputs.resourceId
      }
    ]
    roleAssignments: [
      {
        principalId: identity.outputs.principalId
        principalType: 'ServicePrincipal'
        roleDefinitionIdOrName: 'AcrPull'
      }
    ]
  }
}

module vault 'br/public:avm/res/key-vault/vault:0.14.2' = {
  name: '${stem}-vault'
  params: {
    name: 'kv${globalStem}'
    location: location
    tags: tags
    enableTelemetry: false
    sku: 'standard'
    enableRbacAuthorization: true
    enableSoftDelete: true
    enablePurgeProtection: true
    softDeleteRetentionInDays: vaultSoftDeleteDays
    enableVaultForDeployment: false
    enableVaultForTemplateDeployment: false
    enableVaultForDiskEncryption: false
    publicNetworkAccess: 'Disabled'
    networkAcls: {
      bypass: 'None'
      defaultAction: 'Deny'
    }
    diagnosticSettings: [
      {
        name: 'platform'
        workspaceResourceId: logs.outputs.resourceId
      }
    ]
    roleAssignments: [
      {
        principalId: identity.outputs.principalId
        principalType: 'ServicePrincipal'
        roleDefinitionIdOrName: 'Key Vault Secrets User'
      }
    ]
  }
}

module storage 'br/public:avm/res/storage/storage-account:0.33.1' = {
  name: '${stem}-keyring'
  params: {
    name: 'st${globalStem}'
    location: location
    tags: tags
    enableTelemetry: false
    skuName: keyRingStorageSku
    kind: 'StorageV2'
    allowSharedKeyAccess: false
    defaultToOAuthAuthentication: true
    allowBlobPublicAccess: false
    allowCrossTenantReplication: false
    publicNetworkAccess: 'Disabled'
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    networkAcls: {
      bypass: 'None'
      defaultAction: 'Deny'
    }
    fileServices: {}
    queueServices: {}
    tableServices: {}
    blobServices: {
      isVersioningEnabled: true
      deleteRetentionPolicyEnabled: true
      deleteRetentionPolicyDays: blobSoftDeleteDays
      containerDeleteRetentionPolicyEnabled: true
      containerDeleteRetentionPolicyDays: blobSoftDeleteDays
      containers: [
        {
          name: keyRingContainerName
          publicAccess: 'None'
          roleAssignments: [
            {
              principalId: identity.outputs.principalId
              principalType: 'ServicePrincipal'
              roleDefinitionIdOrName: 'Storage Blob Data Contributor'
            }
          ]
        }
      ]
      diagnosticSettings: [
        {
          name: 'platform'
          workspaceResourceId: logs.outputs.resourceId
        }
      ]
    }
  }
}

module sql 'br/public:avm/res/sql/server:0.22.1' = {
  name: '${stem}-sql'
  params: {
    name: 'sql${globalStem}'
    location: location
    tags: tags
    enableTelemetry: false
    publicNetworkAccess: 'Disabled'
    minimalTlsVersion: '1.2'
    connectionPolicy: 'Proxy'
    // Deviation from the portfolio default (Entra-only SQL auth): RPA.QualityPortal's QualityContext
    // and PeopleContext are EF6 Code-First contexts hard-wired to the classic System.Data.SqlClient
    // ADO.NET provider (see DAL/QualityDbConfiguration.cs). Microsoft never shipped a stable EF6
    // provider for Microsoft.Data.SqlClient, so passwordless Entra/managed-identity SQL authentication
    // is not available until a future EF Core migration (tracked as a follow-up, not a blocker - see
    // the application README). Mixed-mode auth is enabled so the app can use a SQL-authentication
    // contained user (see Grant-DatabaseAccess.sql) instead; the Entra administrator above is retained
    // for DBA/operator access and is never used as the runtime identity.
    administrators: {
      administratorType: 'ActiveDirectory'
      azureADOnlyAuthentication: false
      principalType: sqlAdminPrincipalType
      login: sqlAdminName
      sid: sqlAdminObjectId
      tenantId: tenant().tenantId
    }
    databases: [
      {
        name: databaseName
        availabilityZone: -1
        sku: {
          name: 'GP_S_Gen5_${sqlMaxVcores}'
          tier: 'GeneralPurpose'
          family: 'Gen5'
          capacity: sqlMaxVcores
        }
        minCapacity: sqlMinVcores
        maxSizeBytes: sqlMaxSizeGiB * 1073741824
        autoPauseDelay: -1
        zoneRedundant: sqlZoneRedundant
        requestedBackupStorageRedundancy: sqlBackupRedundancy
        backupShortTermRetentionPolicy: {
          retentionDays: sqlPointInTimeRetentionDays
        }
        backupLongTermRetentionPolicy: sqlLongTermRetention
        diagnosticSettings: [
          {
            name: 'platform'
            workspaceResourceId: logs.outputs.resourceId
          }
        ]
      }
    ]
  }
}

// TD04 (Workflow Session State): the agreed HLD design for the in-progress check-wizard session
// store (see RPA.QualityPortal/Infrastructure/SessionStore.cs). Authenticated with the runtime
// managed identity via a Microsoft Entra access-policy assignment (accessKeysAuthentication is
// disabled), never an access key. The 'default' access policy grants the identity full read/write
// access to the single 'default' database created below.
module redis 'br/public:avm/res/cache/redis-enterprise:0.6.0' = {
  name: '${stem}-redis'
  params: {
    name: 'redis${globalStem}'
    location: location
    tags: tags
    enableTelemetry: false
    skuName: redisSkuName
    highAvailability: redisHighAvailability
    minimumTlsVersion: '1.2'
    publicNetworkAccess: 'Disabled'
    database: {
      accessKeysAuthentication: 'Disabled'
      clientProtocol: 'Encrypted'
      accessPolicyAssignments: [
        {
          userObjectId: identity.outputs.principalId
          accessPolicyName: 'default'
        }
      ]
    }
  }
}

var privateServices = [
  {
    name: 'sql'
    id: resourceId('Microsoft.Sql/servers', 'sql${globalStem}')
    groupId: 'sqlServer'
    zone: 'privatelink${az.environment().suffixes.sqlServerHostname}'
  }
  {
    name: 'vault'
    id: resourceId('Microsoft.KeyVault/vaults', 'kv${globalStem}')
    groupId: 'vault'
    zone: 'privatelink.vaultcore.azure.net'
  }
  {
    name: 'blob'
    id: resourceId('Microsoft.Storage/storageAccounts', 'st${globalStem}')
    groupId: 'blob'
    zone: 'privatelink.blob.${az.environment().suffixes.storage}'
  }
  {
    name: 'registry'
    id: resourceId('Microsoft.ContainerRegistry/registries', 'acr${globalStem}')
    groupId: 'registry'
    zone: 'privatelink.azurecr.io'
  }
  {
    name: 'redis'
    id: resourceId('Microsoft.Cache/redisEnterprise', 'redis${globalStem}')
    groupId: 'redisEnterprise'
    zone: 'privatelink.redis.azure.net'
  }
]

module privateConnections 'modules/private-endpoint.bicep' = [
  for service in privateServices: {
    name: '${stem}-${service.name}-private'
    params: {
      name: '${stem}-${service.name}-pe'
      location: location
      tags: tags
      targetResourceId: service.id
      groupId: service.groupId
      dnsZoneName: service.zone
      vnetResourceId: network.outputs.resourceId
      subnetResourceId: '${network.outputs.resourceId}/subnets/private-endpoints'
    }
    dependsOn: [sql, vault, storage, registry, redis]
  }
]

module monitorScope 'modules/monitor-private-link-scope.bicep' = {
  name: '${stem}-monitor-scope'
  params: {
    name: '${stem}-ampls'
    tags: tags
    workspaceResourceId: logs.outputs.resourceId
    applicationInsightsResourceId: insights.outputs.resourceId
    workspaceAssociationName: 'workspace-${uniqueString(resourceGroup().id, stem)}'
    applicationInsightsAssociationName: 'insights-${uniqueString(resourceGroup().id, stem)}'
  }
}

// The Monitor private-link group requires all five of these DNS zones. The blob zone is the same
// 'privatelink.blob.<storage-suffix>' namespace already created and VNet-linked by the storage private endpoint
// above (see privateServices), so it is referenced here, not recreated, to avoid a duplicate zone/VNet-link.
var monitorNewZoneNames = [
  'privatelink.monitor.azure.com'
  'privatelink.oms.opinsights.azure.com'
  'privatelink.ods.opinsights.azure.com'
  'privatelink.agentsvc.azure-automation.net'
]
var monitorBlobZoneName = 'privatelink.blob.${az.environment().suffixes.storage}'
var monitorZoneNames = [
  'privatelink.monitor.azure.com'
  'privatelink.oms.opinsights.azure.com'
  'privatelink.ods.opinsights.azure.com'
  'privatelink.agentsvc.azure-automation.net'
  monitorBlobZoneName
]

module monitorDnsZones 'modules/monitor-private-dns-zone.bicep' = [
  for zoneName in monitorNewZoneNames: {
    name: '${stem}-monitor-dns-${uniqueString(resourceGroup().id, zoneName)}'
    params: {
      dnsZoneName: zoneName
      tags: tags
      createZone: true
      createVnetLink: false
      vnetResourceId: network.outputs.resourceId
    }
  }
]

module monitorPrivateEndpoint 'modules/monitor-private-endpoint.bicep' = {
  name: '${stem}-monitor-private'
  params: {
    name: '${stem}-monitor-pe'
    location: location
    tags: tags
    amplsResourceId: monitorScope.outputs.resourceId
    subnetResourceId: '${network.outputs.resourceId}/subnets/private-endpoints'
    dnsZoneResourceIds: [for zoneName in monitorZoneNames: resourceId('Microsoft.Network/privateDnsZones', zoneName)]
  }
  // The blob zone is owned by the storage private endpoint (privateConnections); wait for it alongside the
  // four zones created here so every referenced zone exists before the Monitor zone group is written.
  dependsOn: [monitorDnsZones, privateConnections]
}

module monitorDnsLinks 'modules/monitor-private-dns-zone.bicep' = [
  for zoneName in monitorNewZoneNames: {
    name: '${stem}-monitor-link-${uniqueString(resourceGroup().id, zoneName)}'
    params: {
      dnsZoneName: zoneName
      tags: tags
      createZone: false
      createVnetLink: true
      vnetResourceId: network.outputs.resourceId
    }
    dependsOn: [monitorPrivateEndpoint]
  }
]

module environment 'br/public:avm/res/app/managed-environment:0.16.0' = {
  name: '${stem}-environment'
  params: {
    name: '${stem}-env'
    location: location
    tags: tags
    enableTelemetry: false
    infrastructureSubnetResourceId: '${network.outputs.resourceId}/subnets/aca'
    internal: true
    publicNetworkAccess: 'Disabled'
    zoneRedundant: acaZoneRedundant
    workloadProfiles: [
      {
        name: 'Consumption'
        workloadProfileType: 'Consumption'
      }
    ]
    appLogsConfiguration: {
      destination: 'azure-monitor'
    }
    diagnosticSettings: [
      {
        name: 'platform'
        workspaceResourceId: logs.outputs.resourceId
      }
    ]
  }
}

module environmentDns 'modules/internal-environment-dns.bicep' = {
  name: '${stem}-environment-dns'
  params: {
    dnsZoneName: environment.outputs.defaultDomain
    ipv4Address: environment.outputs.staticIp!
    vnetResourceId: network.outputs.resourceId
    tags: tags
  }
}

output applicationHost string = '${applicationName}.${environment.outputs.defaultDomain}'
output applicationOrigin string = 'https://${applicationName}.${environment.outputs.defaultDomain}'
output signInCallback string = 'https://${applicationName}.${environment.outputs.defaultDomain}/signin-oidc'
output signOutCallback string = 'https://${applicationName}.${environment.outputs.defaultDomain}/signout-callback-oidc'
output applicationName string = applicationName
output managedEnvironmentResourceId string = environment.outputs.resourceId
output managedIdentityResourceId string = identity.outputs.resourceId
output managedIdentityPrincipalId string = identity.outputs.principalId
output managedIdentityClientId string = identity.outputs.clientId
output registryName string = registry.outputs.name
output registryLoginServer string = registry.outputs.loginServer
output keyVaultUri string = vault.outputs.uri
output keyVaultName string = vault.outputs.name
output dataProtectionBlobUri string = 'https://${storage.outputs.name}.blob.${az.environment().suffixes.storage}/${keyRingContainerName}/keys.xml'
output dataProtectionKeyIdentifier string = '${vault.outputs.uri}keys/${wrappingKeyName}'
output dataProtectionKeyBootstrap object = {
  subscriptionId: subscription().subscriptionId
  resourceGroupName: resourceGroup().name
  vaultName: vault.outputs.name
  keyName: wrappingKeyName
  wrappingKeySize: wrappingKeySize
  wrappingKeyRotationDays: wrappingKeyRotationDays
  wrappingKeyExpiryDays: wrappingKeyExpiryDays
}
output sqlServerName string = sql.outputs.name
output sqlServerHost string = sql.outputs.fullyQualifiedDomainName
output sqlDatabaseName string = databaseName
output redisName string = redis.outputs.name
output redisHostName string = redis.outputs.hostName
output redisPort int = redis.outputs.port
output applicationInsightsResourceId string = insights.outputs.resourceId
output logAnalyticsResourceId string = logs.outputs.resourceId
output amplsResourceId string = monitorScope.outputs.resourceId
output virtualNetworkResourceId string = network.outputs.resourceId
output applicationPrivateDnsZoneResourceId string = environmentDns.outputs.resourceId
output applicationInternalIpAddress string = environment.outputs.staticIp!
output monitorPrivateEndpointResourceId string = monitorPrivateEndpoint.outputs.resourceId
output monitorPrivateDnsZoneResourceIds array = [
  for zoneName in monitorZoneNames: resourceId('Microsoft.Network/privateDnsZones', zoneName)
]
output acaSubnetCidr string = acaSubnetCidr
