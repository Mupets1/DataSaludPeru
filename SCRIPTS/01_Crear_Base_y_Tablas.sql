/* =============================================================================
   01_Crear_Base_y_Tablas.sql
   Proyecto : DataSalud Peru - CIIN1021P (Base de Datos Avanzadas y Big Data)
   Motor    : SQL Server 2016 SP1 o superior (CREATE OR ALTER, SESSION_CONTEXT, FOR JSON)
   Ejecutar : SSMS, conectado a la instancia, con permiso CREATE DATABASE.
              (Si la base ya existe, solo se necesita permiso db_owner sobre ella.)
   Re-ejecutable: SI. Cada objeto se crea solo si no existe. No borra datos.

   Convencion de esquemas
     stg   = staging (datos crudos tal como llegan + estado de validacion) y cuarentena
     salud = tablas definitivas (hechos IRA y EDA), funciones, triggers y SP de ingesta
     aud   = auditoria, control de lotes y log de errores

   NOTA: este script solo contiene ASCII para evitar problemas de codificacion en SSMS.
   ============================================================================= */

USE master;
GO

-- No se asumen rutas de archivos: SQL Server usa las rutas por defecto de la instancia.
IF DB_ID(N'DataSaludPeru') IS NULL
    CREATE DATABASE DataSaludPeru;
GO

USE DataSaludPeru;
GO

/* -----------------------------------------------------------------------------
   1. ESQUEMAS
   ----------------------------------------------------------------------------- */
IF SCHEMA_ID(N'stg')   IS NULL EXEC (N'CREATE SCHEMA stg   AUTHORIZATION dbo;');
IF SCHEMA_ID(N'salud') IS NULL EXEC (N'CREATE SCHEMA salud AUTHORIZATION dbo;');
IF SCHEMA_ID(N'aud')   IS NULL EXEC (N'CREATE SCHEMA aud   AUTHORIZATION dbo;');
GO

/* -----------------------------------------------------------------------------
   2. aud.Lote_Carga  - un registro por cada lote de ingesta (trazabilidad del ETL)
      Un "lote" agrupa las filas de staging que se validan y cargan juntas.
      es_demo = 1 marca lotes de prueba (05_Pruebas.sql) para no tocar datos reales.
   ----------------------------------------------------------------------------- */
IF OBJECT_ID(N'aud.Lote_Carga', N'U') IS NULL
BEGIN
    CREATE TABLE aud.Lote_Carga
    (
        lote_id                     INT IDENTITY(1,1) NOT NULL
            CONSTRAINT PK_Lote_Carga PRIMARY KEY CLUSTERED,
        dataset                     CHAR(3)       NOT NULL
            CONSTRAINT CK_Lote_Carga_dataset CHECK (dataset IN ('IRA', 'EDA')),
        origen                      NVARCHAR(260) NULL,          -- texto libre: nombre del CSV, etc.
        es_demo                     BIT           NOT NULL CONSTRAINT DF_Lote_Carga_demo DEFAULT (0),
        estado                      VARCHAR(20)   NOT NULL CONSTRAINT DF_Lote_Carga_estado DEFAULT ('CREADO')
            CONSTRAINT CK_Lote_Carga_estado CHECK (estado IN ('CREADO','VALIDADO','CARGANDO','COMPLETADO','ERROR')),
        filas_evaluadas             BIGINT        NULL,
        filas_validas               BIGINT        NULL,
        filas_revision              BIGINT        NULL,
        filas_cargadas              BIGINT        NULL,
        usuario_sql                 SYSNAME       NOT NULL CONSTRAINT DF_Lote_Carga_usuario DEFAULT (SUSER_SNAME()),
        fecha_creacion              DATETIME2(3)  NOT NULL CONSTRAINT DF_Lote_Carga_fecha DEFAULT (SYSDATETIME()),
        fecha_ultima_actualizacion  DATETIME2(3)  NULL,
        mensaje                     NVARCHAR(1000) NULL
    );
END
GO

/* -----------------------------------------------------------------------------
   3. aud.Log_Errores - errores capturados por los bloques CATCH de los procedimientos
      Sin FK a Lote_Carga a proposito: el error debe poder registrarse aunque el lote
      haya sido revertido.
   ----------------------------------------------------------------------------- */
IF OBJECT_ID(N'aud.Log_Errores', N'U') IS NULL
BEGIN
    CREATE TABLE aud.Log_Errores
    (
        error_id      BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Log_Errores PRIMARY KEY CLUSTERED,
        fecha_hora    DATETIME2(3)   NOT NULL CONSTRAINT DF_Log_Errores_fecha DEFAULT (SYSDATETIME()),
        usuario_sql   SYSNAME        NOT NULL CONSTRAINT DF_Log_Errores_usuario DEFAULT (SUSER_SNAME()),
        lote_id       INT            NULL,
        objeto        NVARCHAR(256)  NULL,   -- procedimiento o trigger donde ocurrio el error
        linea         INT            NULL,
        numero_error  INT            NULL,
        severidad     INT            NULL,
        estado_error  INT            NULL,
        mensaje       NVARCHAR(4000) NULL
    );
END
GO

/* -----------------------------------------------------------------------------
   4. aud.Auditoria_DML - tabla de auditoria alimentada por los triggers
      objeto_afectado    : esquema.tabla modificada
      tipo_operacion     : INSERT / UPDATE / DELETE
      fecha_hora         : momento de la operacion
      usuario_sql        : login con el que se conecto (SUSER_SNAME)
      usuario_login_orig : login original (ORIGINAL_LOGIN, util si hay EXECUTE AS)
      id_registro        : PK de la fila afectada (NULL en el resumen de ingesta por bloques)
      filas_afectadas    : 1 por fila; en el resumen de ingesta = tamano del bloque
      valores_anteriores : JSON de la fila antes del cambio (UPDATE/DELETE)
      valores_nuevos     : JSON de la fila despues del cambio (INSERT/UPDATE)
   ----------------------------------------------------------------------------- */
IF OBJECT_ID(N'aud.Auditoria_DML', N'U') IS NULL
BEGIN
    CREATE TABLE aud.Auditoria_DML
    (
        auditoria_id        BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Auditoria_DML PRIMARY KEY CLUSTERED,
        objeto_afectado     NVARCHAR(256) NOT NULL,
        tipo_operacion      VARCHAR(10)   NOT NULL
            CONSTRAINT CK_Auditoria_DML_tipo CHECK (tipo_operacion IN ('INSERT','UPDATE','DELETE')),
        fecha_hora          DATETIME2(3)  NOT NULL CONSTRAINT DF_Auditoria_DML_fecha DEFAULT (SYSDATETIME()),
        usuario_sql         SYSNAME       NOT NULL CONSTRAINT DF_Auditoria_DML_usuario DEFAULT (SUSER_SNAME()),
        usuario_login_orig  SYSNAME       NULL     CONSTRAINT DF_Auditoria_DML_login DEFAULT (ORIGINAL_LOGIN()),
        equipo              NVARCHAR(128) NULL     CONSTRAINT DF_Auditoria_DML_host DEFAULT (HOST_NAME()),
        aplicacion          NVARCHAR(128) NULL     CONSTRAINT DF_Auditoria_DML_app DEFAULT (APP_NAME()),
        id_registro         BIGINT        NULL,
        filas_afectadas     INT           NOT NULL CONSTRAINT DF_Auditoria_DML_filas DEFAULT (1),
        lote_id             INT           NULL,
        valores_anteriores  NVARCHAR(MAX) NULL,
        valores_nuevos      NVARCHAR(MAX) NULL
    );
END
GO

/* -----------------------------------------------------------------------------
   5. STAGING IRA  (columnas en el mismo orden que el CSV, tipos segun el diccionario)
      - Se permiten NULL y valores fuera de rango A PROPOSITO: staging debe aceptar
        el dato tal como llega para poder conservarlo, marcarlo y ponerlo en cuarentena.
      - ubigeo es VARCHAR(20) (no numerico) para poder detectar formatos incorrectos.
      - estado_validacion: PENDIENTE -> VALIDO | REVISION -> CARGADO
      - lote_id acepta NULL porque la carga masiva (siguiente fase) llenara primero
        las columnas del CSV y luego asignara el lote.
   ----------------------------------------------------------------------------- */
IF OBJECT_ID(N'stg.IRA_Staging', N'U') IS NULL
BEGIN
    CREATE TABLE stg.IRA_Staging
    (
        stg_id               BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IRA_Staging PRIMARY KEY CLUSTERED,
        departamento         NVARCHAR(100) NULL,
        provincia            NVARCHAR(100) NULL,
        distrito             NVARCHAR(100) NULL,
        ano                  INT           NULL,
        semana               INT           NULL,
        sub_reg_nt           VARCHAR(10)   NULL,
        ubigeo               VARCHAR(20)   NULL,
        ira_no_neumonia      INT           NULL,
        neumonias_men5       INT           NULL,
        neumonias_60mas      INT           NULL,
        hospitalizados_men5  INT           NULL,
        hospitalizados_60mas INT           NULL,
        defunciones_men5     INT           NULL,
        defunciones_60mas    INT           NULL,
        lote_id              INT           NULL CONSTRAINT FK_IRA_Staging_Lote FOREIGN KEY REFERENCES aud.Lote_Carga (lote_id),
        estado_validacion    VARCHAR(12)   NOT NULL CONSTRAINT DF_IRA_Staging_estado DEFAULT ('PENDIENTE')
            CONSTRAINT CK_IRA_Staging_estado CHECK (estado_validacion IN ('PENDIENTE','VALIDO','REVISION','CARGADO')),
        fecha_carga          DATETIME2(3)  NOT NULL CONSTRAINT DF_IRA_Staging_fecha DEFAULT (SYSDATETIME())
    );
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_IRA_Staging_Lote_Estado' AND object_id = OBJECT_ID(N'stg.IRA_Staging'))
    CREATE NONCLUSTERED INDEX IX_IRA_Staging_Lote_Estado ON stg.IRA_Staging (lote_id, estado_validacion);
GO

/* -----------------------------------------------------------------------------
   6. STAGING EDA
   ----------------------------------------------------------------------------- */
IF OBJECT_ID(N'stg.EDA_Staging', N'U') IS NULL
BEGIN
    CREATE TABLE stg.EDA_Staging
    (
        stg_id               BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_EDA_Staging PRIMARY KEY CLUSTERED,
        departamento         NVARCHAR(100) NULL,
        provincia            NVARCHAR(100) NULL,
        distrito             NVARCHAR(100) NULL,
        ano                  INT           NULL,
        semana               INT           NULL,
        sub_reg_nt           VARCHAR(10)   NULL,
        ubigeo               VARCHAR(20)   NULL,
        episodios_men5       INT           NULL,
        hospitalizados_men5  INT           NULL,
        defunciones_men5     INT           NULL,
        episodios_may5       INT           NULL,
        hospitalizados_may5  INT           NULL,
        defunciones_may5     INT           NULL,
        lote_id              INT           NULL CONSTRAINT FK_EDA_Staging_Lote FOREIGN KEY REFERENCES aud.Lote_Carga (lote_id),
        estado_validacion    VARCHAR(12)   NOT NULL CONSTRAINT DF_EDA_Staging_estado DEFAULT ('PENDIENTE')
            CONSTRAINT CK_EDA_Staging_estado CHECK (estado_validacion IN ('PENDIENTE','VALIDO','REVISION','CARGADO')),
        fecha_carga          DATETIME2(3)  NOT NULL CONSTRAINT DF_EDA_Staging_fecha DEFAULT (SYSDATETIME())
    );
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_EDA_Staging_Lote_Estado' AND object_id = OBJECT_ID(N'stg.EDA_Staging'))
    CREATE NONCLUSTERED INDEX IX_EDA_Staging_Lote_Estado ON stg.EDA_Staging (lote_id, estado_validacion);
GO

/* -----------------------------------------------------------------------------
   7. stg.Registros_Cuarentena - motivos de rechazo (una fila por registro Y por motivo)
      El registro original NO se modifica ni se borra de staging: aqui solo se anota
      por que necesita revision. estado_revision permite el seguimiento manual.
   ----------------------------------------------------------------------------- */
IF OBJECT_ID(N'stg.Registros_Cuarentena', N'U') IS NULL
BEGIN
    CREATE TABLE stg.Registros_Cuarentena
    (
        cuarentena_id    BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_Registros_Cuarentena PRIMARY KEY CLUSTERED,
        lote_id          INT           NOT NULL,
        dataset          CHAR(3)       NOT NULL CONSTRAINT CK_Cuarentena_dataset CHECK (dataset IN ('IRA','EDA')),
        stg_id           BIGINT        NOT NULL,   -- apunta a stg.IRA_Staging o stg.EDA_Staging segun dataset
        codigo_motivo    VARCHAR(40)   NOT NULL,
        detalle_motivo   NVARCHAR(400) NOT NULL,
        ubigeo           VARCHAR(20)   NULL,
        ano              INT           NULL,
        semana           INT           NULL,
        sub_reg_nt       VARCHAR(10)   NULL,
        estado_revision  VARCHAR(15)   NOT NULL CONSTRAINT DF_Cuarentena_revision DEFAULT ('PENDIENTE')
            CONSTRAINT CK_Cuarentena_revision CHECK (estado_revision IN ('PENDIENTE','EN_REVISION','RESUELTO')),
        fecha_registro   DATETIME2(3)  NOT NULL CONSTRAINT DF_Cuarentena_fecha DEFAULT (SYSDATETIME())
    );
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_Cuarentena_Dataset_Stg_Motivo' AND object_id = OBJECT_ID(N'stg.Registros_Cuarentena'))
    CREATE UNIQUE NONCLUSTERED INDEX UX_Cuarentena_Dataset_Stg_Motivo ON stg.Registros_Cuarentena (dataset, stg_id, codigo_motivo);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Cuarentena_Lote' AND object_id = OBJECT_ID(N'stg.Registros_Cuarentena'))
    CREATE NONCLUSTERED INDEX IX_Cuarentena_Lote ON stg.Registros_Cuarentena (lote_id, dataset);
GO

/* -----------------------------------------------------------------------------
   8. TABLAS DEFINITIVAS (dos tablas de hechos separadas)
      Justificacion: IRA y EDA tienen medidas y grupos etarios distintos
        IRA: menores de 5 y mayores de 60 (60mas)    EDA: menores de 5 y mayores de 5 (may5)
      Mezclarlos en una sola tabla obligaria a columnas NULL o a una columna "grupo" con
      significado distinto por dataset. Se integran despues en el Data Warehouse (paso 5)
      mediante dimensiones conformadas (ubigeo, tiempo), no en la capa transaccional.

      Clave natural propuesta: (ubigeo, ano, semana, sub_reg_nt).
      Evidencia: el analisis exploratorio (Pandas) no encontro claves repetidas en ninguno
      de los dos datasets. Se implementa como UNIQUE (no como PK) y se usa una PK subrogada
      BIGINT IDENTITY para que el clustered index sea creciente (sin page splits) y la
      auditoria tenga un identificador estable. Si al cargar staging la consulta de
      verificacion (final de este script) muestra duplicados, esta restriccion debe
      revisarse ANTES de la ingesta masiva.
   ----------------------------------------------------------------------------- */
IF OBJECT_ID(N'salud.IRA_Hechos', N'U') IS NULL
BEGIN
    CREATE TABLE salud.IRA_Hechos
    (
        ira_id               BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_IRA_Hechos PRIMARY KEY CLUSTERED,
        ubigeo               CHAR(6)       NOT NULL,
        ano                  INT           NOT NULL,
        semana               INT           NOT NULL,
        sub_reg_nt           VARCHAR(10)   NOT NULL,
        departamento         NVARCHAR(100) NULL,
        provincia            NVARCHAR(100) NULL,
        distrito             NVARCHAR(100) NULL,
        ira_no_neumonia      INT           NOT NULL,
        neumonias_men5       INT           NOT NULL,
        neumonias_60mas      INT           NOT NULL,
        hospitalizados_men5  INT           NOT NULL,
        hospitalizados_60mas INT           NOT NULL,
        defunciones_men5     INT           NOT NULL,
        defunciones_60mas    INT           NOT NULL,
        lote_id              INT           NOT NULL CONSTRAINT FK_IRA_Hechos_Lote FOREIGN KEY REFERENCES aud.Lote_Carga (lote_id),
        fecha_ingesta        DATETIME2(3)  NOT NULL CONSTRAINT DF_IRA_Hechos_fecha DEFAULT (SYSDATETIME()),
        CONSTRAINT UQ_IRA_Hechos_Clave UNIQUE NONCLUSTERED (ubigeo, ano, semana, sub_reg_nt),
        CONSTRAINT CK_IRA_Hechos_medidas CHECK
        (   ira_no_neumonia >= 0 AND neumonias_men5 >= 0 AND neumonias_60mas >= 0
        AND hospitalizados_men5 >= 0 AND hospitalizados_60mas >= 0
        AND defunciones_men5 >= 0 AND defunciones_60mas >= 0 )
    );
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_IRA_Hechos_Lote' AND object_id = OBJECT_ID(N'salud.IRA_Hechos'))
    CREATE NONCLUSTERED INDEX IX_IRA_Hechos_Lote ON salud.IRA_Hechos (lote_id);
GO

IF OBJECT_ID(N'salud.EDA_Hechos', N'U') IS NULL
BEGIN
    CREATE TABLE salud.EDA_Hechos
    (
        eda_id               BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_EDA_Hechos PRIMARY KEY CLUSTERED,
        ubigeo               CHAR(6)       NOT NULL,
        ano                  INT           NOT NULL,
        semana               INT           NOT NULL,
        sub_reg_nt           VARCHAR(10)   NOT NULL,
        departamento         NVARCHAR(100) NULL,
        provincia            NVARCHAR(100) NULL,
        distrito             NVARCHAR(100) NULL,
        episodios_men5       INT           NOT NULL,
        hospitalizados_men5  INT           NOT NULL,
        defunciones_men5     INT           NOT NULL,
        episodios_may5       INT           NOT NULL,
        hospitalizados_may5  INT           NOT NULL,
        defunciones_may5     INT           NOT NULL,
        lote_id              INT           NOT NULL CONSTRAINT FK_EDA_Hechos_Lote FOREIGN KEY REFERENCES aud.Lote_Carga (lote_id),
        fecha_ingesta        DATETIME2(3)  NOT NULL CONSTRAINT DF_EDA_Hechos_fecha DEFAULT (SYSDATETIME()),
        CONSTRAINT UQ_EDA_Hechos_Clave UNIQUE NONCLUSTERED (ubigeo, ano, semana, sub_reg_nt),
        CONSTRAINT CK_EDA_Hechos_medidas CHECK
        (   episodios_men5 >= 0 AND hospitalizados_men5 >= 0 AND defunciones_men5 >= 0
        AND episodios_may5 >= 0 AND hospitalizados_may5 >= 0 AND defunciones_may5 >= 0 )
    );
END
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_EDA_Hechos_Lote' AND object_id = OBJECT_ID(N'salud.EDA_Hechos'))
    CREATE NONCLUSTERED INDEX IX_EDA_Hechos_Lote ON salud.EDA_Hechos (lote_id);
GO

/* -----------------------------------------------------------------------------
   9. VERIFICACION
   ----------------------------------------------------------------------------- */
-- 9.1 Deben aparecer 8 tablas: aud(3), stg(3), salud(2)
SELECT s.name AS esquema, t.name AS tabla, t.create_date
FROM sys.tables AS t
JOIN sys.schemas AS s ON s.schema_id = t.schema_id
WHERE s.name IN (N'stg', N'salud', N'aud')
ORDER BY s.name, t.name;

-- 9.2 Verificacion de la clave natural (EJECUTAR DESPUES de cargar staging, en la fase de ingesta masiva).
--     Ahora devuelve 0 filas porque staging esta vacio. Si devuelve filas, hay claves repetidas.
SELECT ubigeo, ano, semana, sub_reg_nt, COUNT(*) AS veces
FROM stg.IRA_Staging
WHERE ubigeo IS NOT NULL AND ano IS NOT NULL AND semana IS NOT NULL AND sub_reg_nt IS NOT NULL
GROUP BY ubigeo, ano, semana, sub_reg_nt
HAVING COUNT(*) > 1;

SELECT ubigeo, ano, semana, sub_reg_nt, COUNT(*) AS veces
FROM stg.EDA_Staging
WHERE ubigeo IS NOT NULL AND ano IS NOT NULL AND semana IS NOT NULL AND sub_reg_nt IS NOT NULL
GROUP BY ubigeo, ano, semana, sub_reg_nt
HAVING COUNT(*) > 1;
GO
