plugins {
    id("pulselink.kotlin-library")
    id("pulselink.publish")
}

description = "pulselink4j device profiles and local sessions"

dependencies {
    testImplementation(project(":pulselink-testing"))
    api(project(":pulselink-core"))
    api(project(":pulselink-protocol"))
    api(project(":pulselink-transport"))
    api(project(":pulselink-runtime"))
    implementation(libs.kotlinx.coroutines.core)
    implementation(libs.slf4j.api)
}

tasks.test {
    val scenarios = providers.environmentVariable("PULSELINK_SCENARIOS")
            .orElse(rootProject.file("../spec/scenarios/gatt.json").absolutePath)
    inputs.file(scenarios)
    systemProperty("pulselink.scenarios", scenarios.get())
}
