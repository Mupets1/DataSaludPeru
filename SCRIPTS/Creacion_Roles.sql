USE DataSaludPeru;
GO

-- 1. Crear roles
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'rol_Administrador')
    CREATE ROLE rol_Administrador;

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'rol_Operador')
    CREATE ROLE rol_Operador;

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'rol_Analista')
    CREATE ROLE rol_Analista;
GO

-- 2. Permisos del administrador
GRANT CONTROL ON DATABASE::DataSaludPeru TO rol_Administrador;

-- 3. Permisos del operador
GRANT EXECUTE ON OBJECT::aud.usp_Crear_Lote TO rol_Operador;
GRANT EXECUTE ON OBJECT::stg.usp_Validar_Lote TO rol_Operador;
GRANT EXECUTE ON OBJECT::salud.usp_Ingestar_Lote TO rol_Operador;

-- 4. Permisos del analista
GRANT SELECT ON SCHEMA::salud TO rol_Analista;
GO

-- 5. Verificar roles creados
SELECT name AS Rol
FROM sys.database_principals
WHERE name IN (
    'rol_Administrador',
    'rol_Operador',
    'rol_Analista'
);