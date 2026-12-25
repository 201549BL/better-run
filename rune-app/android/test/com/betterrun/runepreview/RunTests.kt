package com.betterrun.runepreview

import java.io.File
import java.lang.reflect.InvocationTargetException
import java.util.Locale
import java.util.jar.JarFile
import kotlin.system.exitProcess

/** Marks a test. Each one runs on a new instance of its class. */
@Target(AnnotationTarget.FUNCTION)
internal annotation class Test

/** Finds the tests in the compiled jar, so one can't be forgotten in a list. Finding none is a failure too. */
internal fun main(arguments: Array<String>) {
    Locale.setDefault(Locale.US) // The samples have English dates.
    val names = JarFile(File(arguments.single())).use { jar ->
        jar.entries().asSequence().map { it.name }
            .filter { it.startsWith("com/betterrun/") && it.endsWith(".class") }
            .map { it.removeSuffix(".class").replace('/', '.') }.sorted().toList()
    }
    var passed = 0
    var failed = 0
    for (type in names.map { Class.forName(it) }) {
        for (test in type.declaredMethods.filter { it.isAnnotationPresent(Test::class.java) }.sortedBy { it.name }) {
            val name = "${type.simpleName}: ${test.name.substringBefore('$')}"
            try {
                test.invoke(type.getDeclaredConstructor().newInstance())
                passed += 1
            } catch (error: InvocationTargetException) {
                failed += 1
                System.err.println("FAILED $name")
                error.targetException.printStackTrace()
            }
        }
    }
    println("$passed passed, $failed failed")
    if (passed + failed == 0) System.err.println("No tests ran.")
    if (failed > 0 || passed == 0) exitProcess(1)
}
