/* =============================================================================
   02_Funciones.sql
   Proyecto : DataSalud Peru - CIIN1021P
   Requiere : 01_Crear_Base_y_Tablas.sql ejecutado (esquema salud).
   Re-ejecutable: SI (CREATE OR ALTER).

   Funciones (reglas de calidad centralizadas = una sola definicion de "valido"):
     salud.fn_UbigeoValido            escalar : 1 si el ubigeo tiene exactamente 6 digitos
     salud.fn_SemanaEpidemiologicaValida escalar : 1 si la semana esta entre 1 y 53
     salud.fn_UbigeoDescomponer       tabla en linea : separa el ubigeo en codigos INEI
   Se usan en el procedimiento de validacion, en los triggers de integridad y se
   reutilizaran en el ETL del Data Warehouse (dimension geografica).
   ============================================================================= */
USE DataSaludPeru;
GO

/* -----------------------------------------------------------------------------
   salud.fn_UbigeoValido
   Parametro : @ubigeo VARCHAR(20)  texto a evaluar (acepta NULL)
   Retorna   : BIT  1 = valido, 0 = invalido o NULL
   Regla     : exactamente 6 caracteres, todos digitos 0-9 (conserva ceros iniciales).
               Un ubigeo con espacios, letras o 5 digitos es INVALIDO; la funcion NO lo
               corrige (no se inventan correcciones).
   Notas     : SCHEMABINDING + sin acceso a datos => determinista; en SQL Server 2019+
               (compatibilidad 150) el optimizador la expande en linea y es rapida.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER FUNCTION salud.fn_UbigeoValido (@ubigeo VARCHAR(20))
RETURNS BIT
WITH SCHEMABINDING
AS
BEGIN
    RETURN CASE WHEN @ubigeo IS NOT NULL
                 AND @ubigeo LIKE '[0-9][0-9][0-9][0-9][0-9][0-9]'
                THEN 1 ELSE 0 END;
END;
GO

/* -----------------------------------------------------------------------------
   salud.fn_SemanaEpidemiologicaValida
   Parametro : @semana INT  numero de semana (acepta NULL)
   Retorna   : BIT  1 si 1 <= semana <= 53; 0 en otro caso (incluye 0 y NULL)
   Nota      : la semana 0 NO es valida; se trata como anomalia.
   ----------------------------------------------------------------------------- */
CREATE OR ALTER FUNCTION salud.fn_SemanaEpidemiologicaValida (@semana INT)
RETURNS BIT
WITH SCHEMABINDING
AS
BEGIN
    RETURN CASE WHEN @semana IS NOT NULL AND @semana BETWEEN 1 AND 53 THEN 1 ELSE 0 END;
END;
GO

/* -----------------------------------------------------------------------------
   salud.fn_UbigeoDescomponer  (funcion con valor de tabla EN LINEA)
   Parametro : @ubigeo VARCHAR(20)
   Retorna   : una fila con es_valido, cod_departamento (2), cod_provincia (4 = dep+prov),
               cod_distrito (6). Si el ubigeo es invalido, los codigos son NULL.
   Uso       : SELECT h.*, u.cod_departamento FROM salud.IRA_Hechos h
               CROSS APPLY salud.fn_UbigeoDescomponer(h.ubigeo) u;
   ----------------------------------------------------------------------------- */
CREATE OR ALTER FUNCTION salud.fn_UbigeoDescomponer (@ubigeo VARCHAR(20))
RETURNS TABLE
WITH SCHEMABINDING
AS
RETURN
(
    SELECT v.es_valido,
           CASE WHEN v.es_valido = 1 THEN CONVERT(CHAR(2), LEFT(@ubigeo, 2)) END AS cod_departamento,
           CASE WHEN v.es_valido = 1 THEN CONVERT(CHAR(4), LEFT(@ubigeo, 4)) END AS cod_provincia,
           CASE WHEN v.es_valido = 1 THEN CONVERT(CHAR(6), @ubigeo)          END AS cod_distrito
    FROM (SELECT CASE WHEN @ubigeo IS NOT NULL
                       AND @ubigeo LIKE '[0-9][0-9][0-9][0-9][0-9][0-9]'
                      THEN CONVERT(BIT, 1) ELSE CONVERT(BIT, 0) END AS es_valido) AS v
);
GO

/* -----------------------------------------------------------------------------
   VERIFICACION RAPIDA (las pruebas completas estan en 05_Pruebas.sql)
   Resultado esperado: ubigeo_ok = 1,0,0,0 ; semana_ok = 0,1,1,0,0
   ----------------------------------------------------------------------------- */
SELECT salud.fn_UbigeoValido('150101') AS ubigeo_ok_1,
       salud.fn_UbigeoValido('15010')  AS ubigeo_ok_0_cinco_digitos,
       salud.fn_UbigeoValido('15A101') AS ubigeo_ok_0_letra,
       salud.fn_UbigeoValido(NULL)     AS ubigeo_ok_0_nulo;

SELECT salud.fn_SemanaEpidemiologicaValida(0)  AS sem_0,
       salud.fn_SemanaEpidemiologicaValida(1)  AS sem_1,
       salud.fn_SemanaEpidemiologicaValida(53) AS sem_53,
       salud.fn_SemanaEpidemiologicaValida(54) AS sem_54,
       salud.fn_SemanaEpidemiologicaValida(NULL) AS sem_nula;

SELECT * FROM salud.fn_UbigeoDescomponer('150101');   -- 15 / 1501 / 150101
GO

