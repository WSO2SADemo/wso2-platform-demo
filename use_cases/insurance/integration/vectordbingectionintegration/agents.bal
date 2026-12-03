import ballerina/ai;

final ai:Agent aiAgent = check new (
    systemPrompt = {role: string `TestAgent`, instructions: string ``}, model = aiWso2modelprovider
);
